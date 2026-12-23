local helper = require("helper")

-- safe mode's own installer, for when an update broke the updater too (see SafeMode)
describe("Rescue", function()
    local LATEST = "https://github.com/william-spongberg/KindleFetch.koplugin/releases/latest/download/"
        .. "kindlefetch.koplugin.zip"
    local plugin_path, Rescue, release_zip, downloads, failure
    -- whether curl downloads it, and whether it's called off with a tap
    local curl_works, tapped

    -- zip a release whose main.lua says it's v0.5, with more done in its folder first
    local function buildRelease(more)
        local dir = helper.tmpdir("release")
        helper.writeFile(dir .. "/kindlefetch.koplugin/main.lua", "-- v0.5\n")
        helper.run(string.format("cd %s && %s && zip -qry r.zip .", helper.quote(dir), more or "true"))
        release_zip = dir .. "/r.zip"
    end

    local function install()
        failure = nil
        Rescue.install(function(err)
            failure = err
        end)
    end

    local function keepsInstalled()
        assert.are.equal("-- v0.4\n", helper.readFile(plugin_path .. "/main.lua"))
        assert.is_false(helper.exists(plugin_path .. ".new"))
        assert.is_false(helper.exists(plugin_path .. ".backup"))
        assert.are.same({}, helper.state.restart_prompts)
    end

    before_each(function()
        helper.reset()
        plugin_path = helper.tmpdir("plugins") .. "/kindlefetch.koplugin"
        helper.writeFile(plugin_path .. "/main.lua", "-- v0.4\n")
        helper.writeFile(plugin_path .. "/settings/settings.lua", "end end")
        curl_works, tapped, downloads = true, false, {}
        buildRelease()
        helper.stub("socket", {
            try = function(ok, err)
                return ok or error(err, 0)
            end,
        })
        helper.stub("ssl.https", {})
        helper.stubs.trapper.dismissableRunInSubprocess = function(_, task)
            if tapped then
                return false
            end
            return true, task()
        end
        helper.stubExecute("curl -sfL --proto =https", function(cmd)
            table.insert(downloads, cmd:match("'(https[^']+)'"))
            if not curl_works then
                return 127 * 256
            end
            helper.run(string.format("cp %s %s", release_zip, cmd:match("-o ('[^']+')")))
        end)
        Rescue = helper.loadPluginFileFrom(plugin_path, "updater/rescue.lua")
    end)

    after_each(helper.cleanup)

    it("installs the latest release in place of the version that doesn't work", function()
        install()
        assert.is_nil(failure)
        assert.are.same({ LATEST }, downloads)
        assert.are.equal("-- v0.5\n", helper.readFile(plugin_path .. "/main.lua"))
        assert.is_false(helper.exists(plugin_path .. "/settings/settings.lua"))
        assert.is_false(helper.exists(plugin_path .. ".new"))
        assert.is_false(helper.exists(plugin_path .. ".backup"))
        assert.are.same(
            { "The latest Kindle Fetch is installed, which KOReader will use once it restarts." },
            helper.state.restart_prompts
        )
    end)

    it("changes nothing when it's called off", function()
        tapped = true
        install()
        assert.is_nil(failure)
        keepsInstalled()
    end)

    it("keeps the installed version when what downloads can't be unzipped, or isn't Kindle Fetch", function()
        helper.writeFile(release_zip, "<html>Sign in to this Wi-Fi</html>")
        install()
        assert.are.equal("it couldn't be unzipped", failure)
        keepsInstalled()

        buildRelease("mv kindlefetch.koplugin other.koplugin")
        install()
        assert.are.equal("it couldn't be unzipped", failure)
        keepsInstalled()
    end)

    it("keeps the installed version when a link comes with it", function()
        buildRelease("ln -s /tmp kindlefetch.koplugin/out")
        install()
        assert.are.equal("it couldn't be unzipped", failure)
        keepsInstalled()
    end)

    it("puts the installed version back when the new one can't take its place", function()
        local rename = os.rename
        os.rename = function(from, to)
            if from == plugin_path .. ".new/kindlefetch.koplugin" then
                return nil, "Device or resource busy"
            end
            return rename(from, to)
        end
        finally(function()
            os.rename = rename
        end)
        install()
        assert.are.equal("Device or resource busy", failure)
        keepsInstalled()
    end)

    it("doesn't go around KOReader's proxy", function()
        helper.stubs.http.PROXY = "http://10.0.0.1:3128"
        install()
        assert.are.equal("it can't be downloaded through a proxy", failure)
        assert.are.same({}, downloads)
        keepsInstalled()
    end)

    -- as KOReader's own HTTP takes anyone's word for being GitHub
    describe("where curl can't download it, with KOReader's HTTP", function()
        local names, options, location, asked

        before_each(function()
            curl_works = false
            asked = {}
            names = { ["2.5.29.17"] = { dNSName = { "github.com", "www.github.com" } } }
            package.loaded["ssl.https"].tcp = function(given)
                options = given
                return function()
                    return {
                        connect = function(self)
                            self.sock = {
                                getpeercertificate = function()
                                    return {
                                        extensions = function()
                                            return names
                                        end,
                                    }
                                end,
                            }
                            return 1
                        end,
                    }
                end
            end
            location = "https://release-assets.githubusercontent.com/r.zip"
            -- as KOReader's, closing the file once it has all arrived
            helper.stubs.socketutil.file_sink = function(file)
                return function(chunk)
                    return chunk and file:write(chunk) or file:close()
                end
            end
            helper.stubs.http.request = function(request)
                -- as KOReader's follows a redirect without what checks the connection
                assert.is_false(request.redirect)
                table.insert(asked, request.url)
                local ok, err = pcall(function()
                    request.create():connect(request.url:match("//([^/]+)"), 443)
                end)
                if not ok then
                    return nil, err
                end
                if request.url == LATEST then
                    names = names.redirected or names
                    return 1, 302, { location = location }
                end
                request.sink(helper.readFile(release_zip))
                request.sink(nil)
                return 1, 200, {}
            end
        end)

        it("installs it from sites whose certificates are theirs", function()
            names.redirected = { ["2.5.29.17"] = { dNSName = { "*.githubusercontent.com" } } }
            install()
            assert.is_nil(failure)
            assert.are.same({ LATEST, location }, asked)
            assert.are.same({ verify = "peer", cafile = "data/ca-bundle.crt" }, options)
            assert.are.equal("-- v0.5\n", helper.readFile(plugin_path .. "/main.lua"))
        end)

        it("refuses one from a site with another's certificate, or without a name", function()
            for _, other in ipairs({
                { "example.com" },
                { "*.com.example" },
                { "notgithub.com" },
                { "*.github.com" },
                {},
            }) do
                names = { ["2.5.29.17"] = { dNSName = other } }
                install()
                assert.are.equal("it couldn't be downloaded (the certificate isn't for github.com)", failure)
                keepsInstalled()
            end
            names = {}
            install()
            assert.are.equal("it couldn't be downloaded (the certificate isn't for github.com)", failure)
        end)

        it("refuses one it's redirected to another's certificate for", function()
            names.redirected = { ["2.5.29.17"] = { dNSName = { "github.com" } } }
            install()
            assert.are.equal(
                "it couldn't be downloaded (the certificate isn't for release-assets.githubusercontent.com)",
                failure
            )
            keepsInstalled()
        end)

        it("refuses to be redirected to where nobody can be checked, or for ever", function()
            location = "http://release-assets.githubusercontent.com/r.zip"
            install()
            assert.are.equal("it couldn't be downloaded (302)", failure)
            assert.are.same({ LATEST }, asked)
            keepsInstalled()

            location, asked = LATEST, {}
            install()
            assert.are.equal("it couldn't be downloaded (302)", failure)
            assert.are.equal(6, #asked)
            keepsInstalled()
        end)
    end)
end)
