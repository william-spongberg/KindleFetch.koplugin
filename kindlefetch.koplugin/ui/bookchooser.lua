local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local Sites = require("api.sites")
local T = require("ffi/util").template
local _ = require("gettext")

-- asks which of the books a site has in one, e.g. each volume of a set, to download (see Errors.SEVERAL_BOOKS)
local BookChooser = {}

-- list the books in book, as its site has them, then on_chosen(the one chosen)
function BookChooser.show(book, on_chosen)
    local menu
    local items = {}
    for __, choice in ipairs(Sites[book.source].booksIn(book)) do
        table.insert(items, {
            text = choice.display_title,
            mandatory = choice.file_size,
            callback = function()
                UIManager:close(menu)
                on_chosen(choice)
            end,
        })
    end
    local size = Screen:getSize()
    menu = Menu:new {
        title = T(_("Choose one of these %1 to download"), #items),
        item_table = items,
        covers_fullscreen = true,
        is_borderless = true,
        -- (see SettingsPage:newMenu)
        is_popout = false,
        _sui_keep_homescreen = true,
        width = size.w,
        height = size.h,
    }
    UIManager:show(menu)
end

return BookChooser
