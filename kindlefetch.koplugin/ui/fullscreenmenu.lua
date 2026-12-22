local Screen = require("device").screen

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
    -- used, as KOReader goes back to the first
    local onFocusMove, switchItemTable, updateItems = menu.onFocusMove, menu.switchItemTable, menu.updateItems
    function menu:onFocusMove(args)
        self.has_focus = true
        return onFocusMove(self, args)
    end
    function menu:switchItemTable(title, items, itemnumber, ...)
        self.stays_on_page = itemnumber == -1
        switchItemTable(self, title, items, itemnumber, ...)
        self.stays_on_page = false
    end
    function menu:updateItems(select_number, ...)
        local focused = self.has_focus
            and (self.stays_on_page or not select_number)
            and { x = self.selected.x, y = self.selected.y }
        updateItems(self, select_number, ...)
        if focused then
            self:moveFocusTo(focused.x, focused.y)
        end
    end
    return menu
end

return FullScreenMenu
