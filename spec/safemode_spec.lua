local helper = require("helper")

-- what's left when an update doesn't work with this KOReader (it was gone, updates and all, until copied over USB)
describe("SafeMode", function()
    local plugin_path, registered, settings_path

    -- a version of Kindle Fetch that can't be loaded, as main.lua loads it
    local function loadBroken()
        package.preload["kindlefetch"] = function()
            error("kindlefetch.lua:12: attempt to call field 'isKobo' (a nil value)")
        end
        package.loaded["safemode"] = helper.loadPluginFileFrom(plugin_path, "safemode.lua")
        local Plugin = dofile("kindlefetch.koplugin/main.lua")
        Plugin:new {
            ui = {
                menu = {
                    registerToMainMenu = function(_, widget)
                        table.insert(registered, widget)
                    end,
                },
            },
        }
        local menu_items = {}
        registered[1]:addToMainMenu(menu_items)
        return menu_items.kindlefetch
    end

    before_each(function()
        helper.reset()
        plugin_path = helper.tmpdir("plugins") .. "/kindlefetch.koplugin"
        helper.writeFile(plugin_path .. "/main.lua", "-- v0.4")
        helper.writeFile(plugin_path .. "/version.txt", "0.4\n")
        registered = {}
        helper.state.data_dir = helper.tmpdir("data")
        settings_path = helper.state.data_dir .. "/settings/kindlefetch_settings.lua"
    end)

    after_each(function()
        package.preload["kindlefetch"] = nil
        helper.cleanup()
    end)

    it("shows Kindle Fetch's menu, saying it couldn't start, and why", function()
        local menu = loadBroken()
        assert.are.equal("Kindle Fetch", menu.text)
        assert.are.equal("Kindle Fetch couldn't start", menu.sub_item_table[1].text)
        assert.is_truthy(helper.logged("err", "^could not load Kindle Fetch:.*isKobo"))

        menu.sub_item_table[1].callback()
        assert.matches("^Kindle Fetch couldn't start: .*attempt to call field 'isKobo'", helper.lastError())
        assert.matches("See crash.log for where.$", helper.lastError())
    end)

    it("goes back to the version installed before the last update", function()
        helper.writeFile(plugin_path .. ".previous/main.lua", "-- v0.3")
        helper.writeFile(plugin_path .. ".previous/version.txt", "0.3\n")
        local go_back = loadBroken().sub_item_table[2]
        assert.are.equal("Go back to v0.3", go_back.text)
        assert.is_true(go_back.enabled)

        go_back.callback()
        helper.lastShown().ok_callback()
        assert.are.equal("-- v0.3", helper.readFile(plugin_path .. "/main.lua"))
        assert.are.same(
            { "Kindle Fetch has gone back to v0.3, which KOReader will use once it restarts." },
            helper.state.restart_prompts
        )
    end)

    -- which the version gone back to would otherwise offer the next day
    it("doesn't have the version that can't start offered again", function()
        helper.writeFile(plugin_path .. ".previous/main.lua", "-- v0.3")
        helper.writeFile(plugin_path .. ".previous/version.txt", "0.3\n")
        helper.state.settings_files[settings_path] = { skipped_version = "0.2", preferred_languages = { "fr" } }
        loadBroken().sub_item_table[2].callback()
        assert.are.equal("0.2", helper.state.settings_files[settings_path].skipped_version)
        helper.lastShown().ok_callback()

        assert.are.same(
            { skipped_version = "0.4", preferred_languages = { "fr" } },
            helper.state.settings_files[settings_path]
        )
    end)

    it("goes back even when the settings can't be saved", function()
        helper.writeFile(plugin_path .. ".previous/main.lua", "-- v0.3")
        helper.writeFile(plugin_path .. ".previous/version.txt", "0.3\n")
        helper.stubs.luasettings.open = function()
            error("settings folder not found")
        end
        loadBroken().sub_item_table[2].callback()
        helper.lastShown().ok_callback()

        assert.are.equal("-- v0.3", helper.readFile(plugin_path .. "/main.lua"))
        assert.are.equal(1, #helper.state.restart_prompts)
    end)

    -- which put the version that can't start back, while saying it had gone back
    it("only offers the restart when tapped again before restarting", function()
        helper.writeFile(plugin_path .. ".previous/main.lua", "-- v0.3")
        helper.writeFile(plugin_path .. ".previous/version.txt", "0.3\n")
        local menu = loadBroken()
        menu.sub_item_table[2].callback()
        helper.lastShown().ok_callback()
        local shown = #helper.state.shown
        menu.sub_item_table[2].callback()
        -- and from the menu of a book opened since
        local go_back = loadBroken().sub_item_table[2]
        assert.are.equal("Go back to v0.3", go_back.text)
        go_back.callback()

        assert.are.equal(shown, #helper.state.shown)
        assert.are.equal("-- v0.3", helper.readFile(plugin_path .. "/main.lua"))
        assert.are.equal(3, #helper.state.restart_prompts)
    end)

    it("can't go back when no version is kept from before", function()
        local go_back = loadBroken().sub_item_table[2]
        assert.are.equal("Go back to the version before", go_back.text)
        assert.is_false(go_back.enabled)
    end)
end)
