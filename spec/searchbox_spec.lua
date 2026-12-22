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
