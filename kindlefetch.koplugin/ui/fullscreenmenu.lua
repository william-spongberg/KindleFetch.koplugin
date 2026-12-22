local Screen = require("device").screen
local ScreenSize = require("ui.screensize")
local Guard = require("util.guard")

-- what Kindle Fetch's menus have in common: the settings, their lists and the results each fill the screen, and are
-- listed again in place as what's in them changes
local FullScreenMenu = {}

-- a new MenuClass (KOReader's Menu, or one of our own) with options (see Menu)
function FullScreenMenu.new(MenuClass, options)
    -- (as it is now, since the screen may have been turned)
    local size = Screen:getSize()
    options.width, options.height = size.w, size.h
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
    function menu:switchItemTable(title, items, itemnumber, ...)
        self.title = title or self.title
        self.stays_on_page = itemnumber == -1
        self.entry_turned_to = items and items[itemnumber]
        switchItemTable(self, title, items, itemnumber, ...)
        self.stays_on_page, self.entry_turned_to = false, nil
    end
    function menu:updateItems(select_number, ...)
        local focused = self.has_focus
            and (self.stays_on_page or not select_number)
            and { x = self.selected.x, y = self.selected.y }
        updateItems(self, select_number, ...)
        if focused then
            self:moveFocusTo(focused.x, focused.y)
        elseif self.has_focus and self.entry_turned_to then
            for y, row in ipairs(self.layout) do
                if row[1] and row[1].entry == self.entry_turned_to then
                    self:moveFocusTo(1, y)
                end
            end
        end
    end
    -- laid out for the screen's new size, as in Android's split screen, on the page with what was at this one's top
    local top_item, turned_to
    menu.onScreenResize = Guard.wrap("laying a menu out for the screen's new size", function(self)
        local page = self.page
        -- (or before the last time, where no other page was turned to since, so that turning back undoes it)
        if page ~= turned_to then
            local items = self.page_items and self.page_items[page]
            top_item = items and items[1] or (page - 1) * self.perpage + 1
        end
        size = Screen:getSize()
        self.width, self.height = size.w, size.h
        self:init()
        -- (older versions of KOReader have as many to a page whatever its size)
        turned_to = self.getPageNumber and self:getPageNumber(top_item) or page
        self:onGotoPage(turned_to)
    end, Guard.quiet)
    ScreenSize.turnWith(menu)
    return menu
end

return FullScreenMenu
