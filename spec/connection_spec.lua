local helper = require("helper")

describe("Connection", function()
    local Connection, network, ran

    before_each(function()
        helper.reset()
        network = helper.stubs.network
        network.connected = false
        ran = 0
        Connection = require("ui.connection")
    end)

    after_each(helper.cleanup)

    local function run()
        ran = ran + 1
    end

    it("runs what needs one at once where there is one, or as KOReader is set to where there isn't", function()
        Connection.run(run)
        assert.are.equal(0, ran)
        assert.are.equal("turn wifi on", network.prompted)
        network.when_connected()
        assert.are.equal(1, ran)

        network.connected = true
        Connection.run(run)
        assert.are.equal(2, ran)
    end)

    -- when it waited without a word, as if the tap had been missed
    it("offers to turn Wi-Fi on where KOReader is set to ignore that it's off", function()
        helper.state.reader_settings.wifi_enable_action = "ignore"
        network.wifi_on = false
        Connection.run(run)
        assert.is_nil(network.when_connected)
        local message = helper.lastShown()
        assert.are.equal("There's no internet connection.", message.text)
        assert.are.equal("Turn on Wi-Fi", message.ok_text)
        message.ok_callback()
        network.when_connected()
        assert.are.equal(1, ran)

        network.wifi_on = true
        Connection.run(run)
        assert.are.equal("Try again", helper.lastShown().ok_text)
    end)

    it("isn't ignored where there's one", function()
        helper.state.reader_settings.wifi_enable_action = "ignore"
        assert.is_true(Connection.isIgnored())
        network.connected = true
        assert.is_false(Connection.isIgnored())
    end)
end)
