local Notification = require("ui/widget/notification")
local InfoMessage = require("ui/widget/infomessage")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen

local NotifyUtil = {}

-- how long what's too long for a notification shows for, in seconds, unless dismissed first
local LONG_TIMEOUT = 8

-- whether a notification has room for the text, which it shows on one line, cutting the rest off
local function fitsNotification(text)
    local widget = TextWidget:new {
        text = text,
        face = Notification.face,
    }
    local width = widget:getSize().w
    widget:free()
    return width <= Screen:getWidth() - 2 * (Notification.margin + Notification.padding)
end

function NotifyUtil.info(text)
    if fitsNotification(text) then
        Notification:notify(text, Notification.SOURCE_ALWAYS_SHOW, true)
    else
        UIManager:show(InfoMessage:new {
            text = text,
            timeout = LONG_TIMEOUT,
        })
    end
    UIManager:forceRePaint()
end

-- say something in a message that stays until it's dismissed, for what mustn't be missed
function NotifyUtil.message(text)
    UIManager:show(InfoMessage:new {
        text = text,
    })
end

-- say what went wrong in a message that stays until dismissed, as a notification is gone in seconds, read or not
-- on_dismissed is then called, where given, e.g. to ask again, as what's asked would otherwise be over the message
function NotifyUtil.error(text, on_dismissed)
    UIManager:show(InfoMessage:new {
        text = text,
        icon = "notice-warning",
        dismiss_callback = on_dismissed,
    })
end

return NotifyUtil
