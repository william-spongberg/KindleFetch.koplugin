local Notification = require("ui/widget/notification")
local InfoMessage = require("ui/widget/infomessage")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local BD = require("ui/bidi")
local Screen = require("device").screen
local T = require("ffi/util").template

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

-- text with title in place of its %1, cut short where a notification hasn't room for all of it
local function withTitle(text, title)
    local whole = T(text, BD.auto(title))
    if fitsNotification(whole) then
        return whole
    end
    -- the most of its characters there's room for
    local chars = {}
    for char in title:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        table.insert(chars, char)
    end
    local function cutTo(count)
        return T(text, BD.auto(table.concat(chars, "", 1, count):gsub("%s+$", "") .. "…"))
    end
    local fits, too_long = 0, #chars
    while too_long - fits > 1 do
        local count = math.floor((fits + too_long) / 2)
        if fitsNotification(cutTo(count)) then
            fits = count
        else
            too_long = count
        end
    end
    return cutTo(fits)
end

-- say something briefly; title, where given, goes in place of text's %1, as much of it as there's room for, as a longer
-- message takes the next tap, e.g. to turn a page
function NotifyUtil.info(text, title)
    if title then
        text = withTitle(text, title)
    end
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
