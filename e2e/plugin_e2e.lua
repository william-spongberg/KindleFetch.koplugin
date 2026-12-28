local H = require("helpers")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")

describe("KindleFetch", function()
    after_each(function()
        -- close anything left open, back to the file manager
        local FileManager = require("apps/filemanager/filemanager")
        for _, window in ipairs(H.windows()) do
            if window ~= FileManager.instance then
                UIManager:close(window)
            end
        end
        H.pump()
    end)

    it("is loaded from KOReader's data folder", function()
        assert(H.plugin(), "KindleFetch isn't loaded")
        local expected = os.getenv("KO_HOME") .. "/plugins/kindlefetch.koplugin"
        local plugin_path = require("util.pathutil").getPluginPath():gsub("//+", "/")
        H.eq(expected, plugin_path, "plugin path")
        -- and only from there, rather than also from another copy installed in KOReader
        H.eq(expected, (H.plugin().path:gsub("//+", "/")), "path of the plugin being run")
        local copies = 0
        for _, plugin in ipairs(require("pluginloader").enabled_plugins) do
            if plugin.name == "kindlefetch" then
                copies = copies + 1
            end
        end
        H.eq(1, copies, "copies of KindleFetch loaded")
    end)

    it("is first in the Search menu", function()
        local ui = H.fileManager()
        ui.menu:onShowMenu()
        H.pump()
        local first
        for _, tab in ipairs(ui.menu.tab_item_table) do
            if tab.id == "search" or tab.icon == "appbar.search" then
                first = tab[1].text
            end
        end
        ui.menu:onCloseFileManagerMenu()
        H.pump()
        H.eq("Kindle Fetch", first, "first in the Search menu")
    end)

    it("opens search from the Search menu", function()
        H.openMainMenu({ "Kindle Fetch", "Search" })
        local plugin = H.plugin()
        H.waitFor("the search dialog", 10, function()
            return plugin.search_box and H.isShown(plugin.search_box)
        end)
        H.eq("Search for books", plugin.search_box.title, "dialog title")
        H.shot("search-dialog")

        H.tapButton("Cancel")
        assert(not H.isShown(plugin.search_box), "search dialog is still open")
    end)

    it("opens search from a gesture", function()
        UIManager:sendEvent(Event:new("KindleFetch"))
        local dialog = H.waitFor("the search dialog", 10, function()
            return H.find(function(widget)
                return widget.title == "Search for books" and widget.getInputText
            end)
        end)

        H.tapButton("Cancel", dialog)
        assert(not H.isShown(dialog), "search dialog is still open")
    end)

    -- which KOReader only shows where no other is connected, as one always is to a computer
    it("shows the on-screen keyboard to type a search in, and again once the sites are chosen", function()
        local Device = require("device")
        local hasKeyboard = Device.hasKeyboard
        Device.hasKeyboard = function()
            return false
        end
        -- (what KOReader says once it starts would cover the box)
        H.closeAll()
        local ok, err = pcall(function()
            local plugin = H.plugin()
            plugin:setupUI()
            H.pump()
            local dialog = plugin.search_box
            assert(dialog:isKeyboardVisible(), "the keyboard isn't shown with the search box")
            H.shot("search-keyboard")

            H.tapButton(plugin.box:sitesButtonText())
            assert(not dialog:isKeyboardVisible(), "the keyboard covers the sites")
            H.tapAt(20, 20)
            assert(H.isShown(dialog), "the search box has closed with the sites")
            assert(dialog:isKeyboardVisible(), "the keyboard isn't shown again once the sites are closed")
            H.sleep(0.5)
            H.tapButton("Cancel", dialog)
        end)
        Device.hasKeyboard = hasKeyboard
        assert(ok, err)
    end)

    it("changes settings", function()
        local Settings = require("settings.settings")
        -- the setting in the list, once it's as it should be, shown on its right
        local function bookCovers(ticked)
            return H.find(function(widget)
                return widget.text == "Show Book Covers" and widget.mandatory == ticked and widget.onTapSelect
            end)
        end
        H.openMainMenu({ "Kindle Fetch", "Settings" })
        H.waitFor("the settings", 10, function()
            return bookCovers("☑")
        end)
        H.shot("settings")

        H.tap(bookCovers("☑"))
        H.waitFor("book covers to be turned off", 10, function()
            return bookCovers("☐")
        end)
        H.eq(false, Settings:getShowBookCovers(), "show book covers")

        H.tap(bookCovers("☐"))
        H.waitFor("book covers to be turned on", 10, function()
            return Settings:getShowBookCovers()
        end)
    end)

    -- there are pages of languages, and ticking one mustn't go back to the first page
    it("ticks a language on a later page, staying on that page", function()
        local Settings = require("settings.settings")
        local languages = Settings:getPreferredLanguages()

        local ok, err = pcall(function()
            H.openMainMenu({ "Kindle Fetch", "Settings" })
            local settings = H.waitFor("the settings", 10, function()
                return H.find(function(widget)
                    return widget.title == "Kindle Fetch Settings" and widget.item_table
                end)
            end)
            H.tap(H.find(function(widget)
                return type(widget.text) == "string"
                    and widget.text:find("Preferred Languages", 1, true)
                    and widget.onTapSelect
            end))
            local menu = H.waitFor("the languages", 10, function()
                return H.find(function(widget)
                    return widget.title == "Preferred Languages" and widget.item_table
                end)
            end)
            assert(H.isShown(settings), "the settings were closed to show the languages")

            menu:onGotoPage(3)
            H.pump()
            local unticked = H.find(function(widget)
                return type(widget.text) == "string" and widget.text:find("^☐ ") and widget.onTapSelect
            end, menu)
            local language = unticked.text:gsub("^☐ ", "")
            H.tap(unticked)

            H.waitFor(language .. " to be ticked", 10, function()
                return H.find(function(widget)
                    return widget.text == "☑ " .. language and widget.onTapSelect
                end, menu)
            end)
            H.eq(3, menu.page, "page of languages showing")
            assert(H.isShown(menu), "the languages were closed")
            H.shot("settings-languages")

            -- saved once the languages are closed, back in the settings
            menu:onClose()
            H.waitFor("the settings to show the language", 10, function()
                return not H.isShown(menu) and #Settings:getPreferredLanguages() == #languages + 1
            end)
            assert(H.isShown(settings), "the settings aren't showing")
        end)
        Settings:setPreferredLanguages(languages)
        if not ok then
            error(err, 0)
        end
    end)

    it("lists the versions there are to install, with the notes of the one chosen", function()
        local Settings = require("settings.settings")
        H.asDevice(function()
            H.openMainMenu({ "Kindle Fetch", "Settings" })
            H.tap(H.waitFor("the settings", 10, function()
                return H.find(function(widget)
                    return widget.text == "Choose Version" and widget.onTapSelect
                end)
            end))
            H.tap(H.waitFor("the versions", 60, function()
                return H.find(function(widget)
                    return widget.text == "v0.8" and widget.onTapSelect
                end)
            end))
        end)
        H.shot("version-chosen")

        -- never installing it from the tests
        assert(H.findButton("Install"), "not asked whether to install it")
        H.tapButton("Cancel")
        H.eq(true, Settings:getCheckForUpdates(), "check for updates")
    end)

    -- (without sending any)
    it("keeps feedback that was typed until it's sent", function()
        H.openMainMenu({ "Kindle Fetch", "Send feedback" })
        H.tapButton("Report a problem")
        local dialog = H.windows()[1]
        dialog:setInputText("It broke")
        H.shot("feedback")
        H.tapButton("Cancel")
        assert(not H.isShown(dialog), "the feedback is still shown")

        H.openMainMenu({ "Kindle Fetch", "Send feedback" })
        H.tapButton("Report a problem")
        H.eq("It broke", H.windows()[1]:getInputText(), "feedback typed before")
        H.tapButton("Cancel")
    end)

    -- as SimpleUI's home screen, which opens as KOReader starts, covered the offer to update curl, which then kept
    -- KOReader open on exit (#103)
    it("asks what nobody asked for over windows opened after it, closing it as KOReader exits", function()
        local InputDialog = require("ui/widget/inputdialog")
        local Menu = require("ui/widget/menu")
        H.closeAll()
        local question = InputDialog:new { title = "Update curl?", input = "Update curl now?", readonly = true }
        require("ui.secondtap").showUnasked(question)
        local home = Menu:new { title = "Home", item_table = {}, covers_fullscreen = true }
        UIManager:show(home)
        H.pump()
        H.shot("unasked")
        H.eq(question, H.windows()[1], "window on top")
        assert(H.isShown(home), "what was opened after it isn't shown")

        question:handleEvent(Event:new("Exit"))
        assert(not H.isShown(question), "it keeps KOReader open")
    end)

    it("checks for updates when asked", function()
        local since = #H.notifications
        H.asDevice(function()
            H.openMainMenu({ "Kindle Fetch", "Check for updates" })
            H.waitForNotification("Checking for updates", 10, since)
        end)

        -- either up to date, or offering the latest release (which isn't installed here)
        local result = H.waitFor("the update check", 60, function()
            for i = since + 1, #H.notifications do
                if H.notifications[i]:find("up to date", 1, true) then
                    return "up to date"
                end
            end
            if H.findButton("Update") then
                return "update offered"
            end
        end)
        H.shot("update-check")

        -- never update curl or the plugin from the tests
        assert(not H.find(function(widget)
            return widget.title == "Update curl?"
        end), "offered to update curl, which is recent enough in KOReader")
        if result == "update offered" then
            H.tapButton("Skip this version")
        end
    end)
end)
