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

    -- which stayed as it was, off the screen or short of it
    describe("as the screen changes size", function()
        local per_page

        local function resize(w, h, items_per_page)
            helper.state.screen_size = { w = w, h = h }
            per_page = items_per_page
            menu:onScreenResize()
        end

        before_each(function()
            per_page = 12
            -- laid out from its first page, as KOReader's is
            menu.init = function(self)
                self.page, self.page_items = 1, {}
                for i = 1, 60 do
                    local page = math.ceil(i / per_page)
                    self.page_items[page] = self.page_items[page] or {}
                    table.insert(self.page_items[page], i)
                end
            end
            menu.getPageNumber = function(_, item)
                return math.ceil(item / per_page)
            end
            menu:init()
        end)

        it("is laid out to fill it, with its latest title, on the page with what was at the top", function()
            menu:switchItemTable("dune · 60 books", menu.item_table, -1)
            menu:onGotoPage(4)
            resize(800, 600, 5)
            assert.are.same({ 800, 600 }, { menu.width, menu.height })
            assert.are.equal("dune · 60 books", menu.title)
            -- (the 37th, of 36 to 40)
            assert.are.equal(8, menu.page)
        end)

        it("goes back to the page it was on once turned back, unless another was turned to", function()
            menu:onGotoPage(4)
            resize(800, 600, 5)
            resize(600, 800, 12)
            assert.are.equal(4, menu.page)

            resize(800, 600, 5)
            menu:onGotoPage(1)
            resize(600, 800, 12)
            assert.are.equal(1, menu.page)
        end)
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

        -- as once more books have loaded, where it went back to one seen before
        it("goes to the entry turned to", function()
            local entries = { {}, {}, {} }
            menu:onFocusMove({ 0, 1 })
            menu:switchItemTable(nil, entries, 3)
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
