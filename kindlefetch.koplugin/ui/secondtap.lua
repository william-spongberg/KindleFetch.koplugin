local Device = require("device")
local UIManager = require("ui/uimanager")
local ScreenSize = require("ui.screensize")

-- what a second tap, right after the one meant, does, as an unsteady finger's may
local SecondTap = {}

-- so that one on what closed something doesn't land on what was behind it, for a moment once that shows
function SecondTap.ignore()
    UIManager:forceRePaint()
    Device.input:inhibitInputUntil(0.3)
end

-- ignore it on whatever closes the dialog with a tap, whether a button or beside it (keys don't need it)
function SecondTap.ignoreOnClosing(dialog)
    local handleEvent = dialog.handleEvent
    function dialog:handleEvent(event)
        local handled = handleEvent(self, event)
        if event.handler == "onGesture" and not UIManager:isWidgetShown(self) then
            SecondTap.ignore()
        end
        return handled
    end
end

-- show a dialog, ignoring it on whatever closes that
function SecondTap.show(dialog)
    SecondTap.ignoreOnClosing(dialog)
    ScreenSize.follow(dialog)
    UIManager:show(dialog)
end

return SecondTap
