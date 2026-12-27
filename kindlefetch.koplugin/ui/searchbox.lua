local InputDialog = require("ui/widget/inputdialog")
local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local KindleFetchSettings = require("settings.settings")
local Sites = require("api.sites")
local MultiSearch = require("api.multisearch")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local ScreenSize = require("ui.screensize")
local SecondTap = require("ui.secondtap")
local StringUtil = require("util.stringutil")
local T = require("ffi/util").template
local _ = require("gettext")

-- the search box: what's searched for, and on which sites (see chooseSites)
local SearchBox = {}
SearchBox.__index = SearchBox

-- whether source is among the sites in sources
local function isTicked(sources, source)
    for __, ticked in ipairs(sources) do
        if ticked == source then
            return true
        end
    end
    return false
end

-- how many letters of sites' names there's room for on the Sites button
local MAX_SITES_WIDTH = 36

-- what the Sites button says: the sites ticked, or that they all are, or all but one, which is shorter
local function sitesText(sources)
    local offered = MultiSearch.sources()
    if #sources == #offered then
        return _("Sites: All")
    end
    if #sources == 0 then
        return _("Sites: None")
    end
    if #sources == #offered - 1 and #sources > 1 then
        for __, source in ipairs(offered) do
            if not isTicked(sources, source) then
                return T(_("Sites: All but %1"), Sites[source].NAME)
            end
        end
    end
    -- (or how many, where their names are too long for it)
    local names = MultiSearch.sitesName(sources)
    if #sources > 1 and StringUtil.shorten(names, MAX_SITES_WIDTH) ~= names then
        return T(_("Sites: %1 of %2"), #sources, #offered)
    end
    return T(_("Sites: %1"), names)
end

-- what a tap or key press reaches a dialog as
local INPUT_EVENTS = { onGesture = true, onKeyPress = true, onKeyRepeat = true }

-- whether something other than its keyboard or a notification is over the dialog
local function isCovered(dialog)
    local keyboard = dialog._input_widget and dialog._input_widget.keyboard
    for i = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[i].widget
        if widget == dialog then
            return false
        end
        if widget ~= keyboard and not widget.toast then
            return true
        end
    end
    return false
end

function SearchBox:buttons()
    local box, plugin = self, self.plugin
    -- which sites to search (see chooseSites)
    local sites = {
        text = box:sitesButtonText(),
        id = "sites",
        callback = function()
            box:chooseSites()
        end,
    }
    local others = {
        {
            text = _("Cancel"),
            -- so Back and a tap beside the box do the same
            id = "close",
            callback = function()
                UIManager:close(box.dialog)
            end,
        },
        {
            text = _("Recent"),
            id = "recent",
            enabled = #KindleFetchSettings:getRecentSearches() > 0,
            callback = function()
                plugin:showRecentSearches()
            end,
        },
        {
            text = _("Search"),
            -- so the keyboard's enter key searches too
            is_enter_default = true,
            callback = function()
                plugin:performSearch()
            end,
        },
    }
    return { { sites }, others }
end

-- whether all of the search box is above its keyboard, which can cover its buttons where KOReader's DPI is set high
function SearchBox:fits()
    return self.dialog.dialog_frame:getSize().h <= self.dialog[1].dimen.h
end

-- lay the search box out again, keeping what's typed, with less in it from top to bottom where is_compact
function SearchBox:layOut(is_compact)
    local dialog = self.dialog
    local has_keyboard = dialog:isKeyboardVisible()
    -- (closed first, as a Chinese keyboard keeps its suggestions in the box until then)
    dialog:onCloseKeyboard()
    dialog.input = dialog:getInputText()
    dialog:onClose()
    dialog._input_widget:onCloseWidget()
    dialog:free()
    -- what KOReader's dialog works out from the size of the screen, or keeps from the last time it was laid out
    dialog.width, dialog.text_width, dialog.text_height, dialog.keyboard_visible = nil, nil, nil, nil
    dialog._buttons_backup_done = nil
    dialog.condensed = is_compact
    dialog.buttons = self:buttons()
    dialog:init()
    if has_keyboard then
        dialog:onShowKeyboard()
    end
end

-- the search box for sources, or those ticked last, with query where given, searching through plugin
function SearchBox.new(plugin, query, sources)
    -- (those given, as by a site's gesture, are only for this box, so the ones ticked in it aren't kept for the next)
    local box = setmetatable({ plugin = plugin, sources = {}, keeps_sources = sources == nil }, SearchBox)
    local chosen = sources or KindleFetchSettings:getSearchSources()
    local offered = MultiSearch.sources()
    box.offered = offered
    for __, source in ipairs(offered) do
        if isTicked(chosen, source) then
            table.insert(box.sources, source)
        end
    end
    if #box.sources == 0 then
        box.sources = { offered[1] }
    end

    box.dialog = InputDialog:new {
        title = _("Search for books"),
        input = query,
        input_type = "text",
        buttons = box:buttons(),
    }
    if not box:fits() then
        box:layOut(true)
    end
    -- KOReader passes it, for its keyboard, any tap what's over it doesn't take, which pressed its buttons out of sight
    function box.dialog:handleEvent(event)
        if INPUT_EVENTS[event.handler] and isCovered(self) then
            return false
        end
        return InputDialog.handleEvent(self, event)
    end
    -- for the screen's new size, as in Android's split screen
    ScreenSize.onResize(box.dialog, "laying the search box out for the screen's new size", function()
        box:layOut()
        if not box:fits() then
            box:layOut(true)
        end
        UIManager:setDirty("all", "ui")
    end)
    function box.dialog.onKindleFetchLibrariesChanged()
        box:updateSitesButton()
    end
    return box
end

function SearchBox:show()
    UIManager:show(self.dialog)
end

-- show what has changed in the search box, refreshing only where it is
function SearchBox:refresh()
    UIManager:setDirty(self.dialog, function()
        return "ui", self.dialog.dialog_frame.dimen
    end)
end

-- have the sites added (ticked where they're searched) and removed since the box opened, as in the settings over it
function SearchBox:updateSites()
    local offered, ticked, sources = MultiSearch.sources(), KindleFetchSettings:getSearchSources(), {}
    for __, source in ipairs(offered) do
        if isTicked(self.sources, source) or isTicked(ticked, source) and not isTicked(self.offered, source) then
            table.insert(sources, source)
        end
    end
    self.sources, self.offered = sources, offered
end

-- the sites ticked that can be searched now (see MultiSearch.canSearch), in the order they're offered
function SearchBox:sitesToSearch()
    self:updateSites()
    local sources = {}
    for __, source in ipairs(self.sources) do
        if MultiSearch.canSearch(source) then
            table.insert(sources, source)
        end
    end
    return sources
end

-- what the Sites button says: the sites it searches, or those ticked where none can be yet (as Z-Library, logged out)
function SearchBox:sitesButtonText()
    local sources = self:sitesToSearch()
    return sitesText(#sources > 0 and sources or self.sources)
end

-- have the Sites button say which are searched now
function SearchBox:updateSitesButton()
    local sites_button = self.dialog.button_table and self.dialog.button_table:getButtonById("sites")
    if sites_button then
        sites_button:setText(self:sitesButtonText(), sites_button.width)
        self:refresh()
    end
end

-- turn Recent on once there's a search to choose from, or off once they've been cleared
function SearchBox:updateRecent()
    local recent = self.dialog.button_table and self.dialog.button_table:getButtonById("recent")
    if recent then
        recent:enableDisable(#KindleFetchSettings:getRecentSearches() > 0)
        self:refresh()
    end
end

-- show a list to choose from over the box, without its keyboard, which would cover the list, until that's closed
function SearchBox:showList(dialog)
    if self.dialog:isKeyboardVisible() then
        self.dialog:onCloseKeyboard()
        dialog.tap_close_callback = dialog.tap_close_callback
            or function()
                self.dialog:onShowKeyboard()
            end
    end
    -- (which could land beside the box, closing that too and losing what was typed)
    SecondTap.show(dialog)
end

-- tick the sites searched from now on, or by this box where it was given some (Z-Library only once logged into, logging
-- in on ticking), keeping at least one
-- on_search, if given, is called by a Search button beneath them, where there's a search to do again, and the sites
-- ticked before (or given as such) are ticked again where it isn't tapped
function SearchBox:chooseSites(on_search, before)
    local box = self
    local dialog
    local function shownTicked(source)
        return isTicked(box.sources, source) and MultiSearch.canSearch(source)
    end
    local function label(source)
        local text = (shownTicked(source) and "✓ " or "") .. Sites[source].NAME
        if not MultiSearch.canSearch(source) then
            return T(_("%1 (log in)"), text)
        end
        return text
    end
    -- from now on, unless they're only for this box
    local function keep()
        LogUtil.info("searching", table.concat(box.sources, ", "), box.keeps_sources and "from now on" or "for now")
        if box.keeps_sources then
            local saved, err = KindleFetchSettings:setSearchSources(box.sources)
            if not saved then
                NotifyUtil.error(err)
            end
        end
    end
    local function putBack()
        box.sources = before
        box:updateSitesButton()
    end
    local function tick(source, ticked)
        local sources = {}
        for __, site in ipairs(MultiSearch.sources()) do
            if site == source and ticked or site ~= source and isTicked(box.sources, site) then
                table.insert(sources, site)
            end
        end
        box.sources = sources
        if not on_search then
            keep()
        end
        box:updateSitesButton()
    end

    self:updateSites()
    before = before or self.sources
    local rows = {}
    for __, source in ipairs(self.offered) do
        table.insert(rows, {
            {
                text = label(source),
                id = source,
                callback = function()
                    local ticked = shownTicked(source)
                    if ticked and #box:sitesToSearch() == 1 then
                        NotifyUtil.info(_("Choose at least one site to search"))
                        return
                    end
                    local ticked_by_now = box.sources
                    if
                        not ticked
                        and box.plugin:needsLogin(source, function()
                            box.sources = ticked_by_now
                            tick(source, true)
                            if on_search then
                                box:chooseSites(on_search, before)
                            end
                        end)
                    then
                        UIManager:close(dialog)
                        if on_search then
                            putBack()
                        end
                        return
                    end
                    tick(source, not ticked)
                    local button = dialog.buttontable:getButtonById(source)
                    button:setText(label(source), button.width)
                    UIManager:setDirty(dialog, function()
                        return "ui", dialog.movable.dimen
                    end)
                end,
            },
        })
    end
    if on_search then
        table.insert(rows, {
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(dialog)
                    putBack()
                end,
            },
            {
                text = _("Search"),
                callback = function()
                    -- as when Z-Library, the only one ticked, has been logged out of
                    if #box:sitesToSearch() == 0 then
                        NotifyUtil.info(_("Choose at least one site to search"))
                        return
                    end
                    UIManager:close(dialog)
                    keep()
                    on_search()
                end,
            },
        })
    end
    dialog = ButtonDialog:new {
        title = _("Sites"),
        title_align = "center",
        buttons = rows,
        -- on Back or a tap beside it
        tap_close_callback = on_search and putBack or nil,
    }
    self:showList(dialog)
end

return SearchBox
