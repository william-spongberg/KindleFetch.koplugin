local helper = require("helper")

describe("Rollback", function()
    local plugin_path, Rollback

    before_each(function()
        helper.reset()
        plugin_path = helper.tmpdir("plugins") .. "/kindlefetch.koplugin"
        helper.writeFile(plugin_path .. "/main.lua", "-- v0.4")
        helper.writeFile(plugin_path .. "/version.txt", "0.4\n")
        Rollback = require("updater.rollback")
    end)

    after_each(helper.cleanup)

    local function keepPrevious(version)
        helper.writeFile(plugin_path .. ".previous/main.lua", "-- v" .. version)
        helper.writeFile(plugin_path .. ".previous/version.txt", version .. "\n")
    end

    it("says which version is kept from before, when there is one", function()
        assert.is_nil(Rollback.previousVersion(plugin_path))
        keepPrevious("0.3")
        assert.are.equal("0.3", Rollback.previousVersion(plugin_path))
    end)

    it("goes back to it, keeping the version installed now to go forward to again", function()
        keepPrevious("0.3")
        assert.is_true(Rollback.goBack(plugin_path))
        assert.are.equal("-- v0.3", helper.readFile(plugin_path .. "/main.lua"))
        assert.are.equal("-- v0.4", helper.readFile(plugin_path .. ".previous/main.lua"))
        assert.is_false(helper.exists(plugin_path .. ".swap"))

        assert.is_true(Rollback.goBack(plugin_path))
        assert.are.equal("-- v0.4", helper.readFile(plugin_path .. "/main.lua"))
    end)

    it("says which version it has gone back to, until another is installed over it", function()
        keepPrevious("0.3")
        assert.is_nil(Rollback.goneBackTo(plugin_path))
        Rollback.goBack(plugin_path)
        assert.are.equal("0.3", Rollback.goneBackTo(plugin_path))

        helper.writeFile(plugin_path .. "/version.txt", "0.5\n")
        assert.is_nil(Rollback.goneBackTo(plugin_path))
    end)

    -- as by the battery running out, which left a folder that made every later one fail
    describe("after going back was cut short", function()
        before_each(function()
            helper.writeFile(plugin_path .. ".swap/main.lua", "-- v0.5")
            helper.writeFile(plugin_path .. ".swap/version.txt", "0.5\n")
            helper.stubs.ffiutil.purgeDir = function(path)
                helper.run("rm -r " .. helper.quote(path))
                return true
            end
        end)

        it("keeps the version it was leaving, to go forward to again", function()
            assert.are.equal("0.5", Rollback.previousVersion(plugin_path))
            assert.is_true(Rollback.goBack(plugin_path))
            assert.are.equal("-- v0.5", helper.readFile(plugin_path .. "/main.lua"))
            assert.are.equal("-- v0.4", helper.readFile(plugin_path .. ".previous/main.lua"))
        end)

        it("goes back all the same once another version is kept, as after an update since", function()
            keepPrevious("0.3")
            assert.is_true(Rollback.goBack(plugin_path))
            assert.are.equal("-- v0.3", helper.readFile(plugin_path .. "/main.lua"))
            assert.are.equal("-- v0.4", helper.readFile(plugin_path .. ".previous/main.lua"))
            assert.is_false(helper.exists(plugin_path .. ".swap"))
        end)

        -- as whoever works on Kindle Fetch may have installed it
        it("leaves alone what a link it left links to", function()
            keepPrevious("0.3")
            local repository = helper.tmpdir("repository")
            helper.run("rm -r " .. helper.quote(plugin_path .. ".swap"))
            helper.writeFile(repository .. "/main.lua", "-- v0.6")
            helper.run("ln -s " .. helper.quote(helper.abs(repository)) .. " " .. helper.quote(plugin_path .. ".swap"))

            assert.is_true(Rollback.goBack(plugin_path))
            assert.are.equal("-- v0.6", helper.readFile(repository .. "/main.lua"))
            assert.are.equal("-- v0.3", helper.readFile(plugin_path .. "/main.lua"))
        end)
    end)

    it("leaves them as they were when the version before can't be moved into place", function()
        keepPrevious("0.3")
        local rename = os.rename
        os.rename = function(from, to)
            if from == plugin_path .. ".previous" then
                return nil, "Permission denied"
            end
            return rename(from, to)
        end
        finally(function()
            os.rename = rename
        end)

        local ok, err = Rollback.goBack(plugin_path)
        assert.is_nil(ok)
        assert.are.equal("Permission denied", err)
        assert.are.equal("-- v0.4", helper.readFile(plugin_path .. "/main.lua"))
        assert.are.equal("-- v0.3", helper.readFile(plugin_path .. ".previous/main.lua"))
    end)
end)
