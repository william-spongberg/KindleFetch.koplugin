local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local FocusManager = require("ui/widget/focusmanager")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local ProgressWidget = require("ui/widget/progresswidget")
local ButtonTable = require("ui/widget/buttontable")
local Font = require("ui/font")
local Size = require("ui/size")
local Geom = require("ui/geometry")
local Screen = Device.screen
local UIManager = require("ui/uimanager")
local BD = require("ui/bidi")
local Guard = require("util.guard")
local _ = require("gettext")

local DownloadProgress = {}
DownloadProgress.__index = DownloadProgress

-- fixed width for the whole widget's contents to prevent overdrawing, where the screen is as wide as that
local CONTENT_WIDTH = Screen:scaleBySize(280)

-- so that a second tap on Cancel or Hide doesn't land on what was behind them, for a moment once that shows
local function ignoreSecondTap()
    UIManager:forceRePaint()
    Device.input:inhibitInputUntil(0.3)
end

-- on_cancel is called on Cancel; hidden starts it hidden, as when retrying a download whose progress was hidden
function DownloadProgress.new(title, on_cancel, hidden)
    local self = setmetatable({}, DownloadProgress)

    self.title = title
    self.cancelled = false
    self.on_cancel = on_cancel
    self.is_visible = not hidden
    self.percentage = 0
    self.status_text = ""
    self:build()

    return self
end

-- create the widgets, again whenever shown after being hidden, as KOReader frees widgets once they're closed
function DownloadProgress:build()
    local content_width = math.min(CONTENT_WIDTH, Screen:getWidth() - 2 * (Size.padding.large + Size.border.window))

    -- title
    self.text_widget = TextBoxWidget:new {
        text = BD.auto(self.title),
        face = Font:getFace("cfont", 18),
        width = content_width,
        alignment = "center",
    }

    -- download percentage
    self.status_widget = TextWidget:new {
        text = self.status_text,
        face = Font:getFace("cfont", 16),
        width = content_width,
        alignment = "center",
    }

    self.status_container = CenterContainer:new {
        dimen = Geom:new {
            w = content_width,
            -- as tall as its text, whose font is bigger on screens with more dots to the inch
            h = self.status_widget:getSize().h,
        },
        self.status_widget,
    }

    self.bar_widget = ProgressWidget:new {
        width = content_width,
        height = Screen:scaleBySize(16),
        percentage = self.percentage,
    }

    -- half its width each, as in KOReader's own dialogs, so that neither is tapped by mistake for the other
    self.button_table = ButtonTable:new {
        width = content_width + Size.padding.large * 2,
        zero_sep = true,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "cancel",
                    enabled = self.cancellable ~= false,
                    callback = function()
                        self:cancel()
                        ignoreSecondTap()
                    end,
                },
                {
                    text = _("Hide"),
                    id = "hide",
                    enabled = self.cancellable ~= false,
                    callback = function()
                        self:toggleVisibility()
                        ignoreSecondTap()
                    end,
                },
            },
        },
    }
    self.cancel_button = self.button_table:getButtonById("cancel")
    self.hide_button = self.button_table:getButtonById("hide")

    self.frame = FrameContainer:new {
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        radius = Size.radius.window,
        padding = 0,

        VerticalGroup:new {
            align = "center",
            FrameContainer:new {
                bordersize = 0,
                padding = Size.padding.large,
                VerticalGroup:new {
                    align = "center",
                    self.text_widget,
                    VerticalSpan:new {
                        width = Size.padding.default,
                    },
                    self.bar_widget,
                    VerticalSpan:new {
                        width = Size.padding.small,
                    },
                    self.status_container,
                },
            },
            self.button_table,
        },
    }

    -- with keys to move between and press its buttons, and Back to hide it, as devices with keys couldn't reach it
    local progress = self
    self.container = FocusManager:new {
        dimen = Geom:new {
            w = Screen:getWidth(),
            h = Screen:getHeight(),
        },
        layout = self.button_table.layout,
        CenterContainer:new {
            dimen = Geom:new {
                w = Screen:getWidth(),
                h = Screen:getHeight(),
            },
            self.frame,
        },
    }
    -- (which moves between them, rather than the buttons doing it too)
    self.button_table.layout = nil
    if Device:hasKeys() then
        self.container.key_events = self.container.key_events or {}
        self.container.key_events.Close = { { Device.input.group.Back } }
    end
    function self.container.onClose()
        if progress.is_visible then
            progress:toggleVisibility()
        end
        return true
    end
    -- laid out for the screen's new size, as in Android's split screen, in the window that's open
    self.container.onScreenResize = Guard.wrap("laying the progress out for the screen's new size", function()
        local container = progress.container
        progress:build()
        container.dimen, container.layout = progress.container.dimen, progress.container.layout
        container[1] = progress.container[1]
        progress.container = container
        UIManager:setDirty("all", "ui")
    end, Guard.quiet)
end

-- show the widget, refreshing only where it is, as a download refreshes it twice a second and e-ink is slow to
function DownloadProgress:_show()
    UIManager:show(self.container)
    UIManager:setDirty(self.container, function()
        return "ui", self.frame.dimen
    end)
    -- so that a second tap on what started or showed it doesn't land on its buttons
    Device.input:inhibitInputUntil(true)
end

-- take the widget off the screen, refreshing only where it was
function DownloadProgress:_close()
    local frame = self.frame
    UIManager:close(self.container)
    UIManager:setDirty(nil, function()
        return "ui", frame.dimen
    end)
end

function DownloadProgress:show()
    if not self.is_visible then
        return
    end
    self:_show()
end

-- toggle visibility of the progress widget
function DownloadProgress:toggleVisibility()
    self.is_visible = not self.is_visible
    if self.is_visible then
        self:build()
        self:_show()
    else
        self:_close()
    end
end

-- whether Cancel and Hide can be tapped: not while KOReader is held up (see HttpUtil.canCancel), as taps arrive after
function DownloadProgress:setCancellable(cancellable)
    self.cancellable = cancellable
    for __, button in ipairs({ self.cancel_button, self.hide_button }) do
        if cancellable then
            button:enable()
        else
            button:disable()
        end
    end
    if self.is_visible and not self.closed then
        UIManager:setDirty(self.container, function()
            return "ui", self.frame.dimen
        end)
    end
end

-- say what's waited for now (see HttpUtil.sayStatus) at once, as it may hold KOReader up; nil goes back to before
function DownloadProgress:setStatus(status_text)
    if status_text then
        self.status_before = self.status_before or self.status_text
    else
        status_text, self.status_before = self.status_before, nil
    end
    self:update(self.percentage or 0, status_text)
    UIManager:forceRePaint()
end

-- update percentage text and force repaint
function DownloadProgress:update(percentage, status_text)
    if self.cancelled then
        return
    end

    -- keep track of progress while hidden, for when it's shown again
    local changed = percentage ~= self.percentage or (status_text ~= nil and status_text ~= self.status_text)
    self.percentage = percentage
    if status_text then
        self.status_text = status_text
    end
    -- nothing to redraw when it's off screen, or says the same as it did
    if not self.is_visible or not changed then
        return
    end

    self.bar_widget.percentage = percentage
    if status_text then
        self.status_widget:setText(status_text)
    end
    UIManager:setDirty(self.container, function()
        return "ui", self.frame.dimen
    end)
end

function DownloadProgress:cancel()
    -- prevent double cancel
    if self.cancelled then
        return
    end
    self.cancelled = true

    -- trigger cancel function if exists
    if self.on_cancel then
        self.on_cancel()
    end

    self:close()

    -- and stop waiting on what was waited for (set by Trapper:dismissablePopen, see HttpUtil.setTrapWidget)
    local dismiss = self.dismiss_callback
    self.dismiss_callback = nil
    if dismiss then
        dismiss()
    end
end

-- close the widget for good, once (what was being waited for may close it too, as it's cancelled)
function DownloadProgress:close()
    if self.closed then
        return
    end
    self.closed = true
    if not self.is_visible then
        return
    end
    self:_close()
end

return DownloadProgress
