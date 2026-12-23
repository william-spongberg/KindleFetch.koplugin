local helper = require("helper")

describe("SearchBox", function()
    local SearchBox, chosen, offered

    -- the button with the id in the box, as it is now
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
            libgen = { NAME = "Library Genesis" },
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

        it("is as KOReader has it where there's room", function()
            helper.state.above_keyboard = 200
            local box = SearchBox.new({}, "herbert")
            assert.are.same({ { "sites" }, { "close", "recent", "Search" } }, rows(box))
            assert.is_nil(box.dialog.condensed)
        end)

        it("has less space between its rows where there isn't", function()
            helper.state.above_keyboard = 199
            local box = SearchBox.new({}, "herbert")
            assert.is_true(box.dialog.condensed)
            assert.are.equal("herbert", box.dialog.input)
        end)
    end)

    describe("as the screen changes size", function()
        it("is laid out for it, keeping what's typed and its keyboard", function()
            local box = SearchBox.new({}, "her")
            local dialog = box.dialog
            box:show()
            dialog:onShowKeyboard()
            dialog.input_text, dialog.width = "herbert", 480
            local laid_out = 0
            local init = dialog.init
            function dialog:init()
                laid_out = laid_out + 1
                self.keyboard_shown = nil
                init(self)
            end

            -- (the keyboard leaving less room, as when a phone is turned)
            helper.state.above_keyboard = 199
            dialog:onScreenResize()
            assert.are.equal(2, laid_out)
            assert.are.equal(dialog, box.dialog)
            assert.is_nil(dialog.width)
            assert.are.equal("herbert", dialog.input)
            assert.is_true(dialog.condensed)

            helper.state.above_keyboard = 400
            dialog:onScreenResize()
            assert.is_nil(dialog.condensed)
        end)
    end)

    -- which replaced the sites usually searched
    it("keeps the sites ticked for the next search, but not in a box opened for one site", function()
        local plugin = {
            needsLogin = function()
                return false
            end,
        }
        local box = SearchBox.new(plugin, nil, { "gutenberg" })
        tapSite(box, "libgen")
        assert.are.same({ "libgen", "gutenberg" }, box:sitesToSearch())
        assert.are.same({ "libgen" }, chosen)

        tapSite(SearchBox.new(plugin), "gutenberg")
        assert.are.same({ "libgen", "gutenberg" }, chosen)
    end)

    -- which landed beside the box, closing it with what was typed in it
    it("ignores a second tap on what closes a list over it", function()
        require("ui/widget/buttondialog").handleEvent = function(self)
            require("ui/uimanager"):close(self)
        end
        SearchBox.new({}, "herbert"):chooseSites()
        helper.lastShown():handleEvent({ handler = "onGesture" })
        assert.are.equal(0.3, helper.state.input_inhibited)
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

        local list, frame = { "ui", helper.lastShown().movable.dimen }, { "ui", box.dialog.dialog_frame.dimen }
        assert.are.equal(2, #helper.state.refreshes)
        for i, expected in ipairs({ frame, list }) do
            assert.are.equal(expected[1], helper.state.refreshes[i][1])
            assert.are.equal(expected[2].w, helper.state.refreshes[i][2].w)
        end
    end)
end)
