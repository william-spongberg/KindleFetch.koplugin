local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local Guard = require("util.guard")

-- keeping windows on the screen once it's turned, or changes size as in Android's split screen
local ScreenSize = {}

-- the plugin's windows that lay themselves out for it
local laid_out_here = setmetatable({}, { __mode = "k" })

-- have fn lay a window out for the screen's new size; what it does is said where that goes wrong (see Guard)
function ScreenSize.onResize(window, what, fn)
    laid_out_here[window] = true
    window.onScreenResize = Guard.wrap(what, fn, Guard.quiet)
end

-- whether a window behind the plugin's can be laid out, as its own and KOReader's can, but not those another plugin has
-- its own way for: ZenOS's home screen closes all that's over it to open again
local function canLayOut(window)
    return window.onScreenResize and (laid_out_here[window] or not rawget(window, "onScreenResize"))
end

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
    ScreenSize.onResize(dialog, "laying a dialog out for the screen's new size", function()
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
    end)
end

-- put what opened over the window since was_shown (by widget) back behind it, as SimpleUI opens its home screen again
local function bringBack(window, was_shown)
    local shown = UIManager._window_stack
    local own
    for i, other in ipairs(shown) do
        own = other.widget == window and i or own
    end
    local i = #shown
    while own and i > own do
        if shown[i].widget.covers_fullscreen and not was_shown[shown[i].widget] then
            -- (right over the file browser, with the results or anything else the window is over)
            table.insert(shown, 2, table.remove(shown, i))
            own = own + 1
            UIManager:setDirty("all", "ui")
        else
            i = i - 1
        end
    end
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
            local was_shown = {}
            for __, shown in ipairs(UIManager._window_stack) do
                was_shown[shown.widget] = true
            end
            behind:onSetRotationMode(rotation)
            bringBack(self, was_shown)
            -- (or a moment later)
            Guard.nextTick("bringing a window back once the screen's turned", function()
                bringBack(self, was_shown)
            end, Guard.quiet)
            -- (which has the book itself laid out)
            local windows = {}
            for __, shown in ipairs(UIManager._window_stack) do
                if shown.widget ~= reader and canLayOut(shown.widget) then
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
