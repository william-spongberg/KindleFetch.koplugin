local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local BD = require("ui/bidi")
local Downloader = require("api.downloader")
local SecondTap = require("ui.secondtap")
local ScreenSize = require("ui.screensize")
local Errors = require("util.errors")
local Guard = require("util.guard")
local StringUtil = require("util.stringutil")
local _ = require("gettext")

-- the books downloading, downloaded and failed, to choose from, kept up to date while it's open
local DownloadList = {}
DownloadList.__index = DownloadList

-- the last one shown (see isOpen)
local open_dialog

-- how often it's brought up to date, in seconds: half as often as a download's own progress, as there's more to redraw
local UPDATE_INTERVAL = 1
-- how many letters there's always room for, all of them capitals, so that how far along a book is fits after its title,
-- unless a word is longer than this many, as in German, which can leave as many more of a line empty
local MAX_WIDTH, LONG_WORD = 90, 15

-- show it, calling on_read(title, filepath) when a book that has downloaded is chosen, and on_failed(book, err, folder)
-- for one that failed
function DownloadList.show(on_read, on_failed)
    local self = setmetatable({ on_read = on_read, on_failed = on_failed, books = {} }, DownloadList)
    self:listBooks()
    self.dialog = ButtonDialog:new {
        title = _("Downloads"),
        title_align = "center",
        buttons = self:buildButtons(),
    }
    ScreenSize.onResize(self.dialog, "laying the downloads out for the screen's new size", function()
        self:layOutAgain(self.books)
    end)
    ScreenSize.turnWith(self.dialog)
    SecondTap.show(self.dialog)
    open_dialog = self.dialog
    self:keepUp()
end

-- whether it's open, and so says itself how each download goes
function DownloadList.isOpen()
    return UIManager:isWidgetShown(open_dialog)
end

-- the books there are now, those downloading first, and what each is by its id: downloading, else how it last went
local function booksNow()
    local books, by_id = {}, {}
    for __, those in ipairs({ Downloader:getActiveDownloads(), Downloader:getFinishedDownloads() }) do
        for __, book in ipairs(those) do
            table.insert(books, book)
            by_id[book.id] = by_id[book.id] or book
        end
    end
    return books, by_id
end

-- list the books there are now, each staying where it was, so one finishing doesn't move the others as they're tapped
function DownloadList:listBooks()
    local now, by_id = booksNow()
    local books, listed = {}, {}
    local function add(book)
        -- (as a book can be downloaded to several places)
        local key = not book.widget and book.filepath or book.id
        if not listed[key] then
            listed[key] = true
            table.insert(books, book)
        end
    end
    for __, book in ipairs(self.books) do
        if not book.widget then
            add(book)
        elseif by_id[book.id] then
            -- (it's gone where it was cancelled)
            add(by_id[book.id])
        end
    end
    for __, book in ipairs(now) do
        add(book)
    end
    self.books = books
end

-- the type of file a book is, or is to be saved as
local function typeOf(book)
    return book.filepath and book.filepath:match("%.(%w+)$") or book.book and book.book.file_type or ""
end

-- a book's title, then how far along it is, or what it's doing when that isn't known, or it isn't getting further
function DownloadList:textOf(book)
    local progress
    if book.widget then
        -- (which starts with how the last mirror tried went, on a line of its own)
        local status = book.widget.status_text:match("[^\n]*$")
        -- (after a mark that keeps what follows left to right, in Arabic and such)
        progress = status:match("^[\128-\255]*(%d+%%)") or status
    elseif book.failed then
        progress = book.err == Errors.SEVERAL_BOOKS and _("Choose which") or _("Failed")
    else
        progress = _("Downloaded")
    end
    local longest = 0
    -- (other than Chinese and such, which can go on to the next line anywhere)
    for word in book.title:gmatch("[^%s\227-\244]+") do
        longest = math.max(longest, #word:gsub("[\128-\191]", ""))
    end
    local room = MAX_WIDTH - #progress - math.max(0, math.min(longest, MAX_WIDTH / 2) - LONG_WORD)
    -- and which it is of those with the same title, as when it's downloaded as an EPUB and a PDF
    local file_type = typeOf(book)
    for __, other in ipairs(self.books) do
        local others_type = typeOf(other)
        if other.title == book.title and file_type ~= others_type and file_type ~= "" and others_type ~= "" then
            progress = file_type:upper() .. " · " .. progress
            break
        end
    end
    -- (on the same line as the dot before it, where it's over two)
    return BD.auto(StringUtil.shortenTitle(book.title, room)) .. " ·\u{00A0}" .. progress
end

function DownloadList:buildButtons()
    local buttons = {}
    for i, book in ipairs(self.books) do
        table.insert(buttons, {
            {
                id = "book" .. i,
                text = self:textOf(book),
                callback = function()
                    self:choose(self.books[i])
                end,
            },
        })
    end
    return buttons
end

-- show a book's progress, or offer to read it or say why it failed once it's over, which it may be since it was listed
function DownloadList:choose(book)
    UIManager:close(self.dialog)
    if book.widget and not Downloader:showDownload(book.id) then
        book = select(2, booksNow())[book.id]
    end
    if book and book.failed then
        self.on_failed(book.book, book.err, book.folder)
    elseif book and not book.widget then
        self.on_read(book.title, book.filepath)
    end
end

-- bring it up to date after a moment, and so on for as long as it's open
function DownloadList:keepUp()
    Guard.scheduleIn(UPDATE_INTERVAL, "bringing the list of downloads up to date", function()
        if UIManager:isWidgetShown(self.dialog) then
            self:update()
            self:keepUp()
        end
    end, Guard.quiet)
end

function DownloadList:update()
    local before = self.books
    self:listBooks()
    if #self.books == 0 then
        UIManager:close(self.dialog)
    elseif #self.books ~= #before then
        self:layOutAgain(before)
    else
        self:updateTexts()
    end
end

-- whether a row's shown as the one keys have moved to, or show it as that
local function isFocused(button)
    return button.frame and button.frame.invert
end
local function showFocused(button)
    if button.frame then
        button.frame.invert = true
    end
end

-- change what has changed in place, redrawing nothing when that's nothing, as e-ink is slow to
function DownloadList:updateTexts()
    local dialog, changed = self.dialog, false
    for i, book in ipairs(self.books) do
        local button, text = dialog:getButtonById("book" .. i), self:textOf(book)
        if button.text ~= text then
            local focused = isFocused(button)
            -- have it fit its new text, in smaller letters if need be, which it only does where it did for the old one
            button.did_truncation_tweaks = true
            button:setText(text, button.width)
            if focused then
                showFocused(button)
            end
            changed = true
        end
    end
    if changed then
        UIManager:setDirty(dialog, function()
            return "ui", dialog.movable.dimen
        end)
    end
end

-- what keys move between a dialog's buttons in: its table of them on KOReader before v2024.11
local function focusOf(dialog)
    return dialog.selected and dialog or dialog.buttontable
end

-- lay it out for more or fewer books than those before, scrolled to where it was, and with keys on the same book
function DownloadList:layOutAgain(books_before)
    local dialog = self.dialog
    local selected = focusOf(dialog).selected
    local focused = selected and isFocused(dialog:getButtonById("book" .. selected.y))
    local before, scrolled = dialog.movable.dimen, dialog:getScrolledOffset()
    dialog.buttons = self:buildButtons()
    ScreenSize.layOutAgain(dialog)
    if selected then
        local row, book = math.min(selected.y, #self.books), books_before[selected.y]
        for i, now in ipairs(self.books) do
            if book and now.id == book.id then
                row = i
                break
            end
        end
        focusOf(dialog).selected = { x = 1, y = row }
        focusOf(dialog):refocusWidget()
        -- (which only shows it where there's no touchscreen)
        if focused then
            showFocused(dialog:getButtonById("book" .. row))
        end
    end
    if scrolled and dialog.cropping_widget then
        local furthest = dialog.buttontable:getSize().h - dialog.cropping_widget.dimen.h
        scrolled.y = math.min(scrolled.y, math.max(0, furthest))
        dialog:setScrolledOffset(scrolled)
    end
    -- with what was behind it, as it may be smaller now
    UIManager:setDirty("all", function()
        return "ui", before and before:combine(dialog.movable.dimen) or dialog.movable.dimen
    end)
end

return DownloadList
