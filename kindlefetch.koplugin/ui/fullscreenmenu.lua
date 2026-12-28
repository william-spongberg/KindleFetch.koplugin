local Screen = require("device").screen
local ScreenSize = require("ui.screensize")

-- what Kindle Fetch's menus have in common: the settings, their lists and the results each fill the screen, and are
-- listed again in place as what's in them changes
local FullScreenMenu = {}

-- have menu (or its options) fill the screen as it is now, since it may have been turned
local function fillScreen(menu)
    local size = Screen:getSize()
    menu.width, menu.height = size.w, size.h
end

-- a new MenuClass (KOReader's Menu, or one of our own) with options (see Menu)
function FullScreenMenu.new(MenuClass, options)
    fillScreen(options)
    options.covers_fullscreen = true
    options.is_borderless = true
    -- with square corners: rounded ones aren't painted, and show what was on screen before
    options.is_popout = false
    -- so SimpleUI leaves its home screen open behind, which didn't come back with the search box still open
    options._sui_keep_homescreen = true
    local menu = MenuClass:new(options)

    -- listed again on the same page (see Menu.switchItemTable), the row in focus stays so once the arrow keys have been
    -- used, or goes to the entry turned to, as KOReader goes back to the first
    local onFocusMove, switchItemTable, updateItems = menu.onFocusMove, menu.switchItemTable, menu.updateItems
    function menu:onFocusMove(args)
        self.has_focus = true
        return onFocusMove(self, args)
    end
    function menu:updateItems(select_number, ...)
        local focused = self.has_focus and not select_number and { self.selected.x, self.selected.y }
        updateItems(self, select_number, ...)
        if focused then
            self:moveFocusTo(unpack(focused))
        end
    end
    function menu:switchItemTable(title, items, itemnumber, ...)
        self.title = title or self.title
        local focused = self.has_focus and itemnumber == -1 and { self.selected.x, self.selected.y }
        switchItemTable(self, title, items, itemnumber, ...)
        if focused then
            self:moveFocusTo(unpack(focused))
        elseif self.has_focus and items and items[itemnumber] then
            for y, row in ipairs(self.layout) do
                if row[1] and row[1].entry == items[itemnumber] then
                    self:moveFocusTo(1, y)
                end
            end
        end
    end
    -- laid out for the screen's new size, as in Android's split screen, on the page with what was at this one's top
    local top_item, turned_to
    ScreenSize.onResize(menu, "laying a menu out for the screen's new size", function(self)
        local page = self.page
        -- (or before the last time, where no other page was turned to since, so that turning back undoes it)
        if page ~= turned_to then
            local items = self.page_items and self.page_items[page]
            top_item = items and items[1] or (page - 1) * self.perpage + 1
        end
        fillScreen(self)
        self:init()
        -- (older versions of KOReader have as many to a page whatever its size)
        turned_to = self.getPageNumber and self:getPageNumber(top_item) or page
        self:onGotoPage(turned_to)
    end)
    ScreenSize.turnWith(menu)
    return menu
end

return FullScreenMenu
