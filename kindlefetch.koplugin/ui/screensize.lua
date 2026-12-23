local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local Guard = require("util.guard")

-- keeping windows on the screen once it's turned, or changes size as in Android's split screen
local ScreenSize = {}

-- lay a dialog with rows of buttons out again, for as many as it has now and as big as the screen is
function ScreenSize.layOutAgain(dialog)
    dialog.width = math.min(dialog.width or math.huge, math.floor(Screen:getWidth() * 0.9))
    dialog:free()
    -- (what keys move between, which it would otherwise keep)
    dialog.layout = nil
    dialog:init()
end

-- have a dialog follow it, as KOReader's own stay where they were, partly off the screen (but those with a keyboard)
function ScreenSize.follow(dialog)
    if dialog.onScreenResize or dialog.onShowKeyboard then
        return
    end
    local before = Screen:getSize()
    dialog.onScreenResize = Guard.wrap("laying a dialog out for the screen's new size", function()
        local size = Screen:getSize()
        if getmetatable(dialog) == ButtonDialog then
            ScreenSize.layOutAgain(dialog)
        elseif dialog[1] and dialog[1].dimen then
            -- (what it's in the middle of)
            dialog[1].dimen = size
            for __, gestures in pairs(dialog.ges_events or {}) do
                for __, gesture in ipairs(gestures) do
                    local range = gesture.range
                    if type(range) == "table" and range.w == before.w and range.h == before.h then
                        range.w, range.h = size.w, size.h
                    end
                end
            end
        end
        before = size
        UIManager:setDirty("all", "ui")
    end, Guard.quiet)
end

-- have a window that stays open for long turn with the device, along with all that's behind it, as KOReader's own lists
-- do: its sensor only tells the window in front
function ScreenSize.turnWith(window)
    window.onSetRotationMode = Guard.wrap("turning the screen", function(self, rotation)
        if not rotation or rotation == Screen:getRotationMode() then
            return
        end
        local reader = require("apps/reader/readerui").instance
        local behind = reader and reader.view or require("apps/filemanager/filemanager").instance
        if behind then
            behind:onSetRotationMode(rotation)
            -- (which has the book itself laid out)
            local windows = {}
            for __, shown in ipairs(UIManager._window_stack) do
                if shown.widget ~= reader and shown.widget.onScreenResize then
                    table.insert(windows, shown.widget)
                end
            end
            for __, shown in ipairs(windows) do
                shown:onScreenResize(Screen:getSize())
            end
            return true
        end
    end, Guard.quiet)
end

return ScreenSize
