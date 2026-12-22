local InputDialog = require("ui/widget/inputdialog")
local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local KindleFetchSettings = require("settings.settings")
local Sites = require("api.sites")
local MultiSearch = require("api.multisearch")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local Guard = require("util.guard")
local SecondTap = require("ui.secondtap")
local StringUtil = require("util.stringutil")
local T = require("ffi/util").template
local _ = require("gettext")

-- the search box: what's searched for, on which sites (see chooseSites) and narrowed down to what (see chooseScope)
local SearchBox = {}
SearchBox.__index = SearchBox

-- the name of what a search can be narrowed to (see SCOPES in Site), or of searching all a site does
local function scopeName(scope)
    return ({ title = _("Title"), author = _("Author"), isbn = _("ISBN") })[scope] or _("All")
end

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

-- the search box's buttons, with the first two side by side rather than on rows of their own where is_compact
function SearchBox:buttons(is_compact)
    local box, plugin = self, self.plugin
    -- which sites to search (see chooseSites)
    local sites = {
        text = box:sitesButtonText(),
        id = "sites",
        callback = function()
            box:chooseSites()
        end,
    }
    -- what the search is narrowed down to, on the sites that can be (see chooseScope)
    local scope = {
        text = box:scopeButtonText(),
        id = "scope",
        enabled = box:canNarrow(),
        callback = function()
            box:chooseScope()
        end,
    }
    local rows = is_compact and { { sites, scope } } or { { sites }, { scope } }
    table.insert(rows, {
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
    })
    return rows
end

-- whether all of the search box is above its keyboard, which can cover its buttons where KOReader's DPI is set high
function SearchBox:fits()
    return self.dialog.dialog_frame:getSize().h <= self.dialog[1].dimen.h
end

-- lay the search box out again, keeping what's typed, with less in it from top to bottom where is_compact
function SearchBox:layOut(is_compact)
    local dialog = self.dialog
    local has_keyboard = dialog:isKeyboardVisible()
    dialog.input = dialog:getInputText()
    dialog:onClose()
    dialog._input_widget:onCloseWidget()
    dialog:free()
    -- what KOReader's dialog works out from the size of the screen, or keeps from the last time it was laid out
    dialog.width, dialog.text_width, dialog.text_height, dialog.keyboard_visible = nil, nil, nil, nil
    dialog._buttons_backup_done = nil
    dialog.condensed = is_compact
    dialog.buttons = self:buttons(is_compact)
    dialog:init()
    if has_keyboard then
        dialog:onShowKeyboard()
    end
end

-- the search box for sources, or those ticked last, with query and scope where given, searching through plugin
function SearchBox.new(plugin, query, scope, sources)
    local box = setmetatable({ plugin = plugin, scope = scope, sources = {} }, SearchBox)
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
    box.dialog.onScreenResize = Guard.wrap("laying the search box out for the screen's new size", function()
        box:layOut()
        if not box:fits() then
            box:layOut(true)
        end
        UIManager:setDirty("all", "ui")
    end, Guard.quiet)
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

-- whether any of the sites the Sites button says can be narrowed down (see SCOPES in Site), as Z-Library can't
function SearchBox:canNarrow()
    local sources = self:sitesToSearch()
    for __, source in ipairs(#sources > 0 and sources or self.sources) do
        if Sites[source].SCOPES then
            return true
        end
    end
    return false
end

-- what the search is narrowed to, if it is, which is kept for when a site that can be narrowed down is ticked
function SearchBox:narrowedTo()
    return self:canNarrow() and self.scope or nil
end

function SearchBox:scopeButtonText()
    return T(_("Search in: %1"), scopeName(self:narrowedTo()))
end

-- narrow searches to scope (see SCOPES in Site) from now on, or nil for all the sites search
function SearchBox:setScope(scope)
    self.scope = scope
    LogUtil.info("searching", scope and "by " .. scope or "all", "from now on")
    local scope_button = self.dialog.button_table:getButtonById("scope")
    scope_button:setText(self:scopeButtonText(), scope_button.width)
    self:refresh()
end

-- have the Sites button say which are searched now, and the one below it what they're searched for
function SearchBox:updateSitesButton()
    local sites_button = self.dialog.button_table and self.dialog.button_table:getButtonById("sites")
    if sites_button then
        sites_button:setText(self:sitesButtonText(), sites_button.width)
        local scope_button = self.dialog.button_table:getButtonById("scope")
        scope_button:setText(self:scopeButtonText(), scope_button.width)
        scope_button:enableDisable(self:canNarrow())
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

-- show a list to choose from over the box, without its keyboard, which would cover the list
function SearchBox:showList(dialog)
    self.dialog:onCloseKeyboard()
    -- (which could land beside the box, closing that too and losing what was typed)
    SecondTap.show(dialog)
end

-- tick the sites searched from now on (Z-Library only once logged into, logging in on ticking), keeping at least one
-- on_search, if given, is called by a Search button beneath them, where there's a search to do again
function SearchBox:chooseSites(on_search)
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
    local function tick(source, ticked)
        local sources = {}
        for __, site in ipairs(MultiSearch.sources()) do
            if site == source and ticked or site ~= source and isTicked(box.sources, site) then
                table.insert(sources, site)
            end
        end
        box.sources = sources
        LogUtil.info("searching", table.concat(sources, ", "), "from now on")
        local saved, err = KindleFetchSettings:setSearchSources(sources)
        if not saved then
            NotifyUtil.error(err)
        end
        box:updateSitesButton()
    end

    self:updateSites()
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
                    if
                        not ticked
                        and box.plugin:needsLogin(source, function()
                            tick(source, true)
                            if on_search then
                                box:chooseSites(on_search)
                            end
                        end)
                    then
                        UIManager:close(dialog)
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
                    on_search()
                end,
            },
        })
    end
    dialog = ButtonDialog:new {
        title = _("Sites"),
        title_align = "center",
        buttons = rows,
    }
    self:showList(dialog)
end

-- choose what the search box narrows to (see SCOPES in Site): whatever any site can, as the rest search everything
function SearchBox:chooseScope()
    local box = self
    local dialog
    local row = {}
    local scopes, offered = { false }, {}
    for __, source in ipairs(MultiSearch.sources()) do
        for __, scope in ipairs(Sites[source].SCOPES or {}) do
            if not offered[scope] then
                offered[scope] = true
                table.insert(scopes, scope)
            end
        end
    end
    for __, scope in ipairs(scopes) do
        scope = scope or nil
        table.insert(row, {
            text = (scope == box.scope and "✓ " or "") .. scopeName(scope),
            callback = function()
                UIManager:close(dialog)
                box:setScope(scope)
            end,
        })
    end
    dialog = ButtonDialog:new {
        title = _("Search in"),
        title_align = "center",
        buttons = { row },
    }
    self:showList(dialog)
end

return SearchBox
