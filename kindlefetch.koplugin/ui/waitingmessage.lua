local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local Device = require("device")
local UIManager = require("ui/uimanager")
local HttpUtil = require("util.httputil")
local SecondTap = require("ui.secondtap")
local _ = require("gettext")

local WaitingMessage = {}

-- close message (or none) once the wait is over, without calling it off, as KOReader's InfoMessage does as it closes
function WaitingMessage.close(message)
    if message and not message.closed and not message.cancelled then
        message.closed = true
        message.dismiss_callback = nil
        UIManager:close(message)
    end
end

local function layOutAgain(message)
    message:free()
    message:init()
end

-- say what's waited for under the text (see HttpUtil.sayStatus); nil keeps the last, as redrawing would flash
local function addStatus(message, text, field, rebuild)
    function message:setStatus(status)
        if not status or self.closed or self.cancelled then
            return
        end
        local before = self.movable and self.movable.dimen and self.movable.dimen:copy()
        self[field] = text .. "\n\n" .. status
        rebuild(self)
        -- where it was and where it is now, as it may have grown, rather than the whole screen
        UIManager:setDirty("all", function()
            local now = self.movable and self.movable.dimen
            return "ui", now and before and now:combine(before) or now
        end)
        UIManager:forceRePaint()
    end
    return message
end

-- a message saying what's waited for, with Cancel where it can be called off, as taps may be meant for something else:
-- where requests can be (see HttpUtil.canCancel), or can_cancel for what can be whatever makes them
function WaitingMessage.new(text, can_cancel)
    if not (can_cancel or HttpUtil.canCancel()) then
        return addStatus(
            InfoMessage:new {
                text = text,
            },
            text,
            "text",
            layOutAgain
        )
    end

    local message
    -- (set by Trapper:dismissablePopen while it waits)
    local function cancel()
        if message.cancelled then
            return
        end
        message.cancelled = true
        if message.dismiss_callback then
            message.dismiss_callback()
        end
    end
    message = ButtonDialog:new {
        title = text,
        title_align = "center",
        dismissable = false,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    callback = function()
                        UIManager:close(message)
                        cancel()
                    end,
                },
            },
        },
        -- as KOReader's Home key closes it, which left the wait going, and what it was waiting for shown once over
        tap_close_callback = cancel,
    }
    -- (which could land beside the search box, closing it)
    SecondTap.ignoreOnClosing(message)
    -- and as Back does, though a tap beside it doesn't (see dismissable)
    if Device:hasKeys() then
        message.key_events = message.key_events or {}
        message.key_events.Close = { { Device.input.group.Back } }
    end
    return addStatus(message, text, "title", function(self)
        -- (what keys move between, or they'd press Cancel where it was, which did nothing)
        self.layout = nil
        -- which KOReader's dialogs have since v2025.08
        if self.reinit then
            self:reinit()
        else
            layOutAgain(self)
        end
    end)
end

return WaitingMessage
