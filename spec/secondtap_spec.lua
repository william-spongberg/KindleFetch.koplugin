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
        SecondTap.ignoreOnClosing(dialog)
        require("ui/uimanager"):show(dialog)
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
end)
