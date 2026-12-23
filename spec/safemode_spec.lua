local helper = require("helper")

-- what's left when an update doesn't work with this KOReader (it was gone, updates and all, until copied over USB)
describe("SafeMode", function()
    local plugin_path, registered

    -- a version of Kindle Fetch that can't be loaded, as main.lua loads it
    local function loadBroken(kindlefetch)
        package.preload["kindlefetch"] = kindlefetch
            or function()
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

    -- which left Kindle Fetch out of KOReader's menu
    it("shows it for an empty kindlefetch.lua too, which loads as true", function()
        local menu = loadBroken(function() end)
        assert.are.equal("Kindle Fetch couldn't start", menu.sub_item_table[1].text)

        menu.sub_item_table[1].callback()
        assert.matches("^Kindle Fetch couldn't start: kindlefetch.lua is empty or damaged\n", helper.lastError())
    end)

    it("offers to install another version", function()
        local asked = 0
        helper.stub("updater.pluginupdater", {
            chooseVersion = function()
                asked = asked + 1
            end,
        })
        local item = loadBroken().sub_item_table[2]
        assert.are.equal("Choose another version", item.text)
        item.callback()

        assert.are.equal(1, asked)
        assert.is_nil(helper.lastError())
    end)

    describe("when the updater doesn't work either", function()
        before_each(function()
            package.loaded["updater.pluginupdater"] = nil
            package.preload["updater.pluginupdater"] = function()
                error("module 'util.request' not found")
            end
        end)

        after_each(function()
            package.preload["updater.pluginupdater"] = nil
            package.preload["updater.rescue"] = nil
        end)

        -- choose another version, and accept what's offered instead
        local function accept()
            loadBroken().sub_item_table[2].callback()
            local offer = helper.lastShown()
            assert.are.equal(
                "The versions to choose from can't be listed. Install the latest version of Kindle Fetch instead?",
                offer.text
            )
            assert.is_truthy(helper.logged("err", "^could not list the versions to choose from:.*util.request"))
            offer.ok_callback()
        end

        it("offers to install the latest version without it", function()
            local installs = 0
            helper.stub("updater.rescue", {
                install = function()
                    installs = installs + 1
                end,
            })
            accept()
            assert.are.equal(1, installs)
            assert.is_nil(helper.lastError())
        end)

        it("says why that didn't work, and where to get one", function()
            helper.stub("updater.rescue", {
                install = function(failed)
                    failed("it couldn't be downloaded (404)")
                end,
            })
            accept()
            assert.are.equal(
                "Kindle Fetch can't install another version: it couldn't be downloaded (404)\n\n"
                    .. "Copy one over USB instead, from github.com/william-spongberg/KindleFetch.koplugin/releases",
                helper.lastError()
            )
        end)

        it("says where to get one when that's broken too", function()
            package.loaded["updater.rescue"] = nil
            package.preload["updater.rescue"] = function()
                error("rescue.lua:1: unexpected symbol")
            end
            accept()
            assert.matches("^Kindle Fetch can't install another version: see crash.log for why\n", helper.lastError())
            assert.is_truthy(helper.logged("err", "^could not install the latest version:.*unexpected symbol"))
        end)
    end)
end)
