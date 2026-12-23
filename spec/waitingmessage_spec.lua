local helper = require("helper")

describe("WaitingMessage", function()
    local WaitingMessage, CurlVersion

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        CurlVersion = require("util.curlversion")
        WaitingMessage = require("ui.waitingmessage")
    end)

    after_each(helper.cleanup)

    -- e.g. which of a site's mirrors is being tried, so a wait that takes a while doesn't look stuck
    describe("says what's being waited for now beneath what it says", function()
        it("with a Cancel button, where the wait can be called off", function()
            CurlVersion.canFetch = function()
                return true
            end
            local message = WaitingMessage.new("Searching Library Genesis...")

            message:setStatus("Trying libgen.li (mirror 1 of 2)...")
            assert.are.equal("Searching Library Genesis...\n\nTrying libgen.li (mirror 1 of 2)...", message.title)
        end)

        -- rather than the whole screen, which flashed on e-ink each time
        it("refreshing only where the message was and is", function()
            CurlVersion.canFetch = function()
                return true
            end
            local message = WaitingMessage.new("Searching Library Genesis...")
            local Geom = require("ui/geometry")
            message.movable = { dimen = Geom:new { x = 30, y = 300, w = 540, h = 200 } }
            local combined
            function message:reinit()
                self.movable = { dimen = Geom:new { x = 30, y = 280, w = 540, h = 240 } }
                self.movable.dimen.combine = function(_, other)
                    combined = other.h
                    return "both"
                end
            end

            message:setStatus("Trying libgen.li (mirror 1 of 2)...")
            assert.are.same({ "ui", "both" }, helper.state.refresh)
            assert.are.equal(200, combined)
        end)

        -- as KOReader keeps the buttons keys move between, which then pressed Cancel where it was before
        it("with Cancel still pressed by keys", function()
            CurlVersion.canFetch = function()
                return true
            end
            local message = WaitingMessage.new("Searching Library Genesis...")
            message.layout = { { "Cancel, where it was" } }
            local kept = "not laid out again"
            function message:reinit()
                kept = self.layout
            end

            message:setStatus("Trying libgen.li (mirror 1 of 2)...")
            assert.is_nil(kept)
        end)

        -- whose dialogs have no reinit, which failed the search
        it("before KOReader v2025.08 too", function()
            CurlVersion.canFetch = function()
                return true
            end
            local message = WaitingMessage.new("Searching Library Genesis...")
            require("ui/widget/buttondialog").reinit = nil
            local laid_out = 0
            message.init = function()
                laid_out = laid_out + 1
            end

            message:setStatus("Trying libgen.li (mirror 1 of 2)...")
            assert.are.equal("Searching Library Genesis...\n\nTrying libgen.li (mirror 1 of 2)...", message.title)
            assert.is_true(message.freed)
            assert.are.equal(1, laid_out)
        end)

        it("without one, where it can't", function()
            CurlVersion.canFetch = function()
                return false
            end
            local message = WaitingMessage.new("Searching Library Genesis...")

            message:setStatus("Trying libgen.li (mirror 1 of 2)...")
            assert.are.equal("Searching Library Genesis...\n\nTrying libgen.li (mirror 1 of 2)...", message.text)
        end)
    end)

    -- which did nothing, though it's how to leave anything on Android
    it("is closed by Back, where the wait can be called off", function()
        helper.stubs.device.keys = true
        CurlVersion.canFetch = function()
            return true
        end
        local message = WaitingMessage.new("Searching Library Genesis...")
        assert.are.same({ { { "Back" } } }, message.key_events.Close)
        -- which has the dialog say so as it closes
        message.tap_close_callback()
        assert.is_true(message.cancelled)
        assert.is_false(message.dismissable)
    end)

    -- which landed beside the search box behind it, closing that too
    it("ignores a second tap on Cancel", function()
        CurlVersion.canFetch = function()
            return true
        end
        local message = WaitingMessage.new("Searching Library Genesis...")
        local called_off = false
        message.dismiss_callback = function()
            called_off = true
        end
        helper.tap(message, message.buttons[1][1].callback)
        assert.is_true(helper.wasClosed(message))
        assert.is_true(called_off)
        assert.are.equal(0.3, helper.state.input_inhibited)
    end)

    -- e.g. a download in a process of its own, whatever downloads it
    it("has a Cancel button where told that the wait can be called off", function()
        CurlVersion.canFetch = function()
            return false
        end
        assert.is_nil(WaitingMessage.new("Downloading...").buttons)

        local message, dismissed = WaitingMessage.new("Downloading...", true), 0
        message.dismiss_callback = function()
            dismissed = dismissed + 1
        end
        message.buttons[1][1].callback()
        assert.are.equal("Cancel", message.buttons[1][1].text)
        assert.is_true(message.cancelled)
        assert.are.equal(1, dismissed)
    end)

    -- as it's about to say something else or close, and laying it out again in between would only flash
    it("keeps saying the last, rather than going back to what it said before", function()
        CurlVersion.canFetch = function()
            return true
        end
        local message = WaitingMessage.new("Searching Library Genesis...")

        message:setStatus("Looking up Library Genesis mirrors...")
        message:setStatus(nil)
        assert.are.equal("Searching Library Genesis...\n\nLooking up Library Genesis mirrors...", message.title)
    end)

    -- which KOReader's InfoMessage would, saying it was dismissed whenever it closes
    it("doesn't call off what it was waiting for as it closes", function()
        CurlVersion.canFetch = function()
            return false
        end
        local message = WaitingMessage.new("Searching Library Genesis...")
        local called_off = false
        message.dismiss_callback = function()
            called_off = true
        end
        require("ui/uimanager"):show(message)

        WaitingMessage.close(message)
        assert.is_true(helper.wasClosed(message))
        assert.is_true(message.closed)
        assert.is_false(called_off)
        -- once, and nothing where nothing was waited for
        WaitingMessage.close(message)
        WaitingMessage.close(nil)
        assert.are.equal(1, #helper.state.closed)
    end)

    it("says nothing more once it has closed", function()
        CurlVersion.canFetch = function()
            return true
        end
        local message = WaitingMessage.new("Searching Library Genesis...")
        message.closed = true

        message:setStatus("Trying libgen.li (mirror 1 of 2)...")
        assert.are.equal("Searching Library Genesis...", message.title)
    end)
end)
