local helper = require("helper")

describe("FullScreenMenu", function()
    local menu

    before_each(function()
        helper.reset()
        menu = require("ui.fullscreenmenu").new(require("ui/widget/menu"), {
            title = "Preferred Languages",
            item_table = { { text = "Untick all" }, { text = "English" }, { text = "German" } },
        })
        menu:updateItems(1)
    end)

    after_each(helper.cleanup)

    it("fills the screen, keeping its options", function()
        assert.are.equal(600, menu.width)
        assert.are.equal(800, menu.height)
        assert.is_true(menu.covers_fullscreen)
        assert.are.equal("Preferred Languages", menu.title)
    end)

    describe("listed again", function()
        -- which unticked every language when German was pressed twice
        it("keeps the focus on the row pressed with the arrow keys", function()
            menu:onFocusMove({ 0, 2 })
            menu:switchItemTable(nil, menu.item_table, -1)
            assert.are.equal(3, menu.selected.y)

            -- as once a book has downloaded
            menu:updateItems()
            assert.are.equal(3, menu.selected.y)
        end)

        it("goes to the first on turning to another page, or listing something else", function()
            menu:onFocusMove({ 0, 2 })
            menu:updateItems(1, true)
            assert.are.equal(1, menu.selected.y)

            menu:onFocusMove({ 0, 2 })
            menu:switchItemTable(nil, menu.item_table, 1)
            assert.are.equal(1, menu.selected.y)
        end)

        it("leaves the focus alone where the arrow keys aren't used", function()
            menu.moveFocusTo = function()
                error("shown on a touch screen")
            end
            menu:switchItemTable(nil, menu.item_table, -1)
            menu:updateItems()
        end)
    end)
end)
