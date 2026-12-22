local helper = require("helper")

describe("SearchBox", function()
    local SearchBox, chosen, offered

    -- the button with the id in the box, as it is now
    local function button(box, id)
        return box.dialog.button_table:getButtonById(id)
    end

    -- tap a site in the list of them, as its name starts with a tick where it's ticked
    local function tapSite(box, source)
        box:chooseSites()
        local list = helper.lastShown()
        list.buttontable:getButtonById(source).callback()
        require("ui/uimanager"):close(list)
    end

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        helper.stub("api.sites", {
            libgen = { NAME = "Library Genesis", SCOPES = { "title", "author", "isbn" } },
            gutenberg = { NAME = "Project Gutenberg" },
        })
        offered, chosen = { "libgen", "gutenberg" }, { "libgen" }
        helper.stub("api.multisearch", {
            sources = function()
                return offered
            end,
            canSearch = function()
                return true
            end,
            sitesName = function(sources)
                return table.concat(sources, " and ")
            end,
        })
        helper.stub("settings.settings", {
            getSearchSources = function()
                return chosen
            end,
            setSearchSources = function(_, sources)
                chosen = sources
                return true
            end,
            getRecentSearches = function()
                return {}
            end,
        })
        SearchBox = require("ui.searchbox")
    end)

    after_each(helper.cleanup)

    -- which covered Cancel, Recent and Search with KOReader's DPI set high
    describe("above the keyboard", function()
        local function rows(box)
            local ids = {}
            for i, row in ipairs(box.dialog.buttons) do
                ids[i] = {}
                for j, b in ipairs(row) do
                    ids[i][j] = b.id or b.text
                end
            end
            return ids
        end

        it("has Sites and Search in on rows of their own where there's room", function()
            helper.state.above_keyboard = 250
            local box = SearchBox.new({}, "herbert")
            assert.are.same({ { "sites" }, { "scope" }, { "close", "recent", "Search" } }, rows(box))
            assert.is_nil(box.dialog.condensed)
        end)

        it("has them side by side where there isn't", function()
            helper.state.above_keyboard = 249
            local box = SearchBox.new({}, "herbert")
            assert.are.same({ { "sites", "scope" }, { "close", "recent", "Search" } }, rows(box))
            assert.is_true(box.dialog.condensed)
            assert.are.equal("herbert", box.dialog.input)
        end)
    end)

    describe("as the screen changes size", function()
        it("is laid out for it, keeping what's typed, its keyboard and what was chosen", function()
            local box = SearchBox.new({}, "her")
            local dialog = box.dialog
            box:show()
            dialog:onShowKeyboard()
            dialog.input_text, dialog.width = "herbert", 480
            box.scope = "author"
            local laid_out = 0
            local init = dialog.init
            function dialog:init()
                laid_out = laid_out + 1
                self.keyboard_shown = nil
                init(self)
            end

            -- (the keyboard leaving less room, as when a phone is turned)
            helper.state.above_keyboard = 200
            dialog:onScreenResize()
            assert.are.equal(2, laid_out)
            assert.are.equal(dialog, box.dialog)
            assert.is_nil(dialog.width)
            assert.are.equal("herbert", dialog.input)
            assert.are.equal("Search in: Author", button(box, "scope").text)
            assert.are.equal(2, #dialog.buttons)

            helper.state.above_keyboard = 400
            dialog:onScreenResize()
            assert.are.equal(3, #dialog.buttons)
            assert.is_nil(dialog.condensed)
        end)
    end)

    -- which landed beside the box, closing it with what was typed in it
    describe("a second tap on what closes a list over the box", function()
        local ButtonDialog, list

        before_each(function()
            ButtonDialog = require("ui/widget/buttondialog")
            local box = SearchBox.new({}, "herbert")
            box:chooseScope()
            list = helper.lastShown()
        end)

        it("is ignored for a moment, but only once the list has closed", function()
            ButtonDialog.handleEvent = function()
                return true
            end
            assert.is_true(list:handleEvent({ handler = "onGesture" }))
            assert.is_nil(helper.state.input_inhibited)

            ButtonDialog.handleEvent = function(self)
                self.buttons[1][3].callback()
                return true
            end
            assert.is_true(list:handleEvent({ handler = "onGesture" }))
            assert.are.equal(0.3, helper.state.input_inhibited)
        end)

        it("doesn't matter with keys", function()
            ButtonDialog.handleEvent = function(self)
                require("ui/uimanager"):close(self)
            end
            list:handleEvent({ handler = "onKeyPress" })
            assert.is_nil(helper.state.input_inhibited)
        end)
    end)

    -- as the whole screen takes longer, and flickers, on e-ink
    it("only refreshes where it and its lists are as what they say changes", function()
        local box = SearchBox.new({
            needsLogin = function()
                return false
            end,
        }, "herbert")
        helper.state.refreshes = {}
        tapSite(box, "gutenberg")
        box:chooseScope()
        helper.lastShown().buttons[1][3].callback()

        local list, frame = { "ui", helper.lastShown().movable.dimen }, { "ui", box.dialog.dialog_frame.dimen }
        assert.are.equal(3, #helper.state.refreshes)
        for i, expected in ipairs({ frame, list, frame }) do
            assert.are.equal(expected[1], helper.state.refreshes[i][1])
            assert.are.equal(expected[2].w, helper.state.refreshes[i][2].w)
        end
    end)

    -- which did nothing there, without saying so
    describe("Search in", function()
        local plugin

        before_each(function()
            plugin = {
                needsLogin = function()
                    return false
                end,
            }
        end)

        it("is greyed out while only sites that can't be narrowed down are ticked", function()
            local box = SearchBox.new(plugin, "dune", nil, { "gutenberg" })
            assert.is_false(button(box, "scope").enabled)

            tapSite(box, "libgen")
            assert.is_true(button(box, "scope").enabled)
        end)

        it("remembers what was chosen for when one that can be is ticked again", function()
            local box = SearchBox.new(plugin, "herbert", "author")
            assert.are.equal("Search in: Author", button(box, "scope").text)
            assert.is_true(button(box, "scope").enabled)

            tapSite(box, "gutenberg")
            assert.are.equal("Search in: Author", button(box, "scope").text)
            tapSite(box, "libgen")
            assert.are.equal("Search in: All", button(box, "scope").text)
            assert.is_false(button(box, "scope").enabled)

            tapSite(box, "libgen")
            assert.are.equal("Search in: Author", button(box, "scope").text)
            assert.are.equal("author", box.scope)
        end)
    end)
end)
