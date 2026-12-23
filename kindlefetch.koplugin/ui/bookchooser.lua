local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local SecondTap = require("ui.secondtap")
local Sites = require("api.sites")
local FullScreenMenu = require("ui.fullscreenmenu")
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
    menu = FullScreenMenu.new(Menu, {
        title = T(_("Choose one of these %1 to download"), #items),
        item_table = items,
    })
    UIManager:show(menu)
    -- (as it opens by itself once they're looked up, where something else may be being tapped)
    SecondTap.ignore()
end

return BookChooser
