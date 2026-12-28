local Device = require("device")
local UIManager = require("ui/uimanager")
local InputDialog = require("ui/widget/inputdialog")
local SecondTap = require("ui.secondtap")
local _ = require("gettext")

-- KOReader's dialogs, as several places show them (PluginUpdater in safe mode too, so this needs little of the plugin)
local Dialogs = {}

-- a dialog of kind, e.g. ButtonDialog, with options, whose buttons each close it before doing what they do
function Dialogs.closedByButtons(kind, options)
    local dialog
    for __, row in ipairs(options.buttons) do
        for __, button in ipairs(row) do
            local callback = button.callback
            button.callback = function()
                UIManager:close(dialog)
                callback()
            end
        end
    end
    dialog = kind:new(options)
    return dialog
end

-- ask something in text, which can be scrolled, with a row of buttons that each close it first
-- (unasked: it opens by itself, see SecondTap.showUnasked)
function Dialogs.ask(title, text, buttons, unasked)
    local show = unasked and SecondTap.showUnasked or SecondTap.show
    show(Dialogs.closedByButtons(InputDialog, {
        title = title,
        input_type = "text",
        input = text,
        readonly = true,
        -- on Back or a tap outside, which only puts it off, rather than turning it down
        onCloseDialog = function(self)
            UIManager:close(self)
            return true
        end,
        buttons = { buttons },
    }))
end

-- show a form to type in, of kind (InputDialog or MultiInputDialog), with options, a Cancel, and a button that says
-- ok_text, which the keyboard's enter key presses too, calling on_ok(form)
function Dialogs.showForm(kind, options, ok_text, on_ok)
    local form
    options.buttons = {
        {
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(form)
                end,
            },
            {
                text = ok_text,
                is_enter_default = true,
                callback = function()
                    on_ok(form)
                end,
            },
        },
    }
    form = kind:new(options)
    SecondTap.show(form)
    form:onShowKeyboard()
end

-- have Back, on devices with one, close widget, as its onClose does
function Dialogs.closeOnBack(widget)
    if Device:hasKeys() then
        widget.key_events = widget.key_events or {}
        widget.key_events.Close = { { Device.input.group.Back } }
    end
end

return Dialogs
