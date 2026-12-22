local helper = require("helper")

describe("DownloadProgress", function()
    local cancels, widget

    before_each(function()
        helper.reset()
        cancels = 0
        widget = require("ui.downloadprogress").new("Dune", function()
            cancels = cancels + 1
        end)
    end)

    it("shows the book title", function()
        assert.are.equal("Dune", widget.text_widget.text)
    end)

    it("shows and closes", function()
        widget:show()
        assert.are.equal(widget.container, helper.lastShown())

        widget:close()
        assert.is_true(helper.wasClosed(widget.container))
    end)

    -- which couldn't be reached on devices with keys rather than a touch screen
    it("is hidden with the Back key, with its buttons reachable with the others", function()
        helper.stubs.device.keys = true
        widget = require("ui.downloadprogress").new("Dune", function() end)
        widget:show()
        -- (KOReader's group of keys that are Back)
        assert.are.same({ { { "Back" } } }, widget.container.key_events.Close)
        assert.are.same({ { widget.cancel_button, widget.hide_button } }, widget.container.layout)

        assert.is_true(widget.container:onClose())
        assert.is_false(widget.is_visible)
        assert.is_true(helper.wasClosed(widget.container))
        assert.are.equal(0, cancels)
    end)

    it("is laid out in the same window as the screen changes size, with how far along it is", function()
        widget:show()
        widget:setCancellable(false)
        local container, buttons = widget.container, widget.button_table
        widget.percentage = 0.5
        helper.state.screen_size = { w = 200, h = 300 }
        container:onScreenResize()

        assert.are.equal(container, widget.container)
        assert.are_not.equal(buttons, widget.button_table)
        assert.are.equal(widget.frame, container[1][1])
        assert.are.equal(200, container.dimen.w)
        assert.is_true(widget.bar_widget.width < 200)
        assert.are.equal(0.5, widget.bar_widget.percentage)
        assert.is_false(widget.cancel_button.enabled)
        assert.is_true(widget.hide_button.enabled ~= false)
        assert.are.same({ { widget.cancel_button, widget.hide_button } }, container.layout)
        assert.are.equal(1, #helper.state.shown)
    end)

    -- ignoring them for as long as KOReader's own dialogs do lost a tap on Hide that came right away
    it("ignores a second tap on Download, but no more than that, so it can be hidden right away", function()
        widget:show()
        assert.are.equal(0.3, helper.state.input_inhibited)

        widget:toggleVisibility()
        helper.state.input_inhibited = nil
        widget:toggleVisibility()
        assert.are.equal(0.3, helper.state.input_inhibited)
    end)

    it("says what it's given at first, before it's shown", function()
        widget = require("ui.downloadprogress").new("Dune", nil, false, "Finding a download link...")
        assert.are.equal("Finding a download link...", widget.status_widget.text)
    end)

    it("ignores taps for a moment once cancelled or hidden with one, but not keys once hidden with Back", function()
        widget:show()
        widget.hide_button.callback()
        assert.are.equal(0.3, helper.state.input_inhibited)

        widget:toggleVisibility()
        helper.state.input_inhibited = nil
        widget.container:onClose()
        assert.is_nil(helper.state.input_inhibited)

        widget:toggleVisibility()
        widget.cancel_button.callback()
        assert.are.equal(0.3, helper.state.input_inhibited)
    end)

    -- a fixed height cut the text off on screens with more dots to the inch, where its font is bigger
    it("makes room for its status, whatever the screen", function()
        assert.are.equal(widget.status_widget:getSize().h, widget.status_container.dimen.h)
    end)

    it("updates the progress bar and status", function()
        widget:update(0.25, "25% · 1.0 / 4.0 MB")
        assert.are.equal(0.25, widget.bar_widget.percentage)
        assert.are.equal("25% · 1.0 / 4.0 MB", widget.status_widget.text)

        widget:update(0.5)
        assert.are.equal(0.5, widget.bar_widget.percentage)
        assert.are.equal("25% · 1.0 / 4.0 MB", widget.status_widget.text)
    end)

    -- an e-ink screen is slow to refresh, and a download updates its progress twice a second
    it("only refreshes the part of the screen it takes up", function()
        widget.frame.dimen = { x = 100, y = 300, w = 400, h = 200 }
        widget:show()
        widget:update(0.5, "50%")
        widget:close()

        assert.are.same({
            { "ui", widget.frame.dimen },
            { "ui", widget.frame.dimen },
            { "ui", widget.frame.dimen },
        }, helper.state.refreshes)
    end)

    it("doesn't refresh the screen while the progress stays the same", function()
        widget:show()
        widget:update(0.5, "50% · 1.0 / 2.0 MB")
        local refreshes = #helper.state.refreshes

        widget:update(0.5, "50% · 1.0 / 2.0 MB")
        widget:update(0.5)
        assert.are.equal(refreshes, #helper.state.refreshes)

        widget:update(0.5, "50% · 1.1 / 2.0 MB")
        assert.are.equal(refreshes + 1, #helper.state.refreshes)
    end)

    it("can be hidden while the download continues, and shown again", function()
        widget:show()
        local hidden_container = widget.container
        widget:toggleVisibility()
        assert.is_false(widget.is_visible)
        assert.is_true(helper.wasClosed(hidden_container))

        -- not redrawn or closed again while hidden
        widget:update(0.5, "50%")
        assert.are.equal(0, widget.bar_widget.percentage)
        local closes = #helper.state.closed
        widget:close()
        assert.are.equal(closes, #helper.state.closed)
        widget:show()
        assert.are.equal(1, #helper.state.shown)

        widget:toggleVisibility()
        assert.is_true(widget.is_visible)
        assert.are.equal(widget.container, helper.lastShown())
    end)

    -- KOReader frees widgets once closed, so showing the same ones again would crash
    it("makes new widgets when shown again, with the progress made while hidden", function()
        widget:show()
        local old = {
            container = widget.container,
            text = widget.text_widget,
            status = widget.status_widget,
            bar = widget.bar_widget,
        }
        widget:toggleVisibility()
        widget:update(0.5, "50% · 1.0 / 2.0 MB")
        widget:toggleVisibility()

        assert.are_not.equal(old.container, widget.container)
        assert.are_not.equal(old.text, widget.text_widget)
        assert.are_not.equal(old.status, widget.status_widget)
        assert.are_not.equal(old.bar, widget.bar_widget)
        assert.are.equal("Dune", widget.text_widget.text)
        assert.are.equal("50% · 1.0 / 2.0 MB", widget.status_widget.text)
        assert.are.equal(0.5, widget.bar_widget.percentage)
        assert.are.equal("Hide", widget.hide_button.text)
    end)

    it("cancels once and stops updating", function()
        widget:show()
        widget.cancel_button.callback()
        widget.cancel_button.callback()

        assert.are.equal(1, cancels)
        assert.is_true(widget.cancelled)
        assert.is_true(helper.wasClosed(widget.container))

        widget:update(0.5, "50%")
        assert.are.equal(0, widget.bar_widget.percentage)
    end)

    -- such as the download link being looked up, before the download starts (see Trapper:dismissablePopen)
    it("calls off what's being waited for when cancelled, once it has closed", function()
        local dismissed = 0
        widget:show()
        widget.dismiss_callback = function()
            assert.is_true(helper.wasClosed(widget.container))
            dismissed = dismissed + 1
        end

        widget.cancel_button.callback()
        widget.cancel_button.callback()
        assert.are.equal(1, dismissed)
        assert.are.equal(1, cancels)
    end)

    -- what was being waited for may close it too, as it's cancelled
    it("is only closed once", function()
        widget:show()
        widget:close()
        widget:close()
        widget.cancel_button.callback()
        assert.are.equal(1, #helper.state.closed)
    end)

    it("can be cancelled without a cancel callback", function()
        widget = require("ui.downloadprogress").new("Dune")
        widget:cancel()
        assert.is_true(widget.cancelled)
    end)
end)
