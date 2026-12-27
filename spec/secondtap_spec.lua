local helper = require("helper")

describe("SecondTap", function()
    local SecondTap, dialog

    before_each(function()
        helper.reset()
        SecondTap = require("ui.secondtap")
        dialog = {
            handleEvent = function(self, event)
                if event.closes then
                    require("ui/uimanager"):close(self)
                end
                return "handled"
            end,
        }
        SecondTap.show(dialog)
        assert.are.equal(dialog, helper.lastShown())
    end)

    after_each(helper.cleanup)

    it("is ignored for a moment on what closes a dialog, once what was behind it shows", function()
        local repainted
        helper.stubs.uimanager.forceRePaint = function()
            repainted = helper.state.input_inhibited == nil
        end
        assert.are.equal("handled", dialog:handleEvent({ handler = "onGesture", closes = true }))
        assert.is_true(repainted)
        assert.are.equal(0.3, helper.state.input_inhibited)
    end)

    it("isn't while the dialog stays open, as on a tick", function()
        assert.are.equal("handled", dialog:handleEvent({ handler = "onGesture" }))
        assert.is_nil(helper.state.input_inhibited)
    end)

    it("isn't with keys", function()
        dialog:handleEvent({ handler = "onKeyPress", closes = true })
        assert.is_nil(helper.state.input_inhibited)
    end)

    -- as SimpleUI's home screen covered one, which KOReader then stayed open for on exit (#103)
    it("keeps a dialog nobody asked for over the others, closing it as KOReader exits", function()
        SecondTap.showUnasked(dialog)
        assert.is_true(dialog.modal)
        dialog:onExit()
        assert.is_true(helper.wasClosed(dialog))
    end)
end)
