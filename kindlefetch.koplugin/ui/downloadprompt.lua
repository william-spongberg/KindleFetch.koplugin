local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FocusManager = require("ui/widget/focusmanager")
local FrameContainer = require("ui/widget/container/framecontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local HorizontalSpan = require("ui/widget/horizontalspan")
local TextBoxWidget = require("ui/widget/textboxwidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local GestureRange = require("ui/gesturerange")
local Button = require("ui/widget/button")
local ButtonTable = require("ui/widget/buttontable")
local TextWidget = require("ui/widget/textwidget")
local ImageWidget = require("ui/widget/imagewidget")
local Notification = require("ui/widget/notification")
local DownloadMgr = require("ui/downloadmgr")
local Font = require("ui/font")
local Size = require("ui/size")
local Geom = require("ui/geometry")
local Device = require("device")
local Screen = Device.screen
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local BD = require("ui/bidi")
local util = require("util")
local LogUtil = require("util.logutil")
local FileUtil = require("util.fileutil")
local NotifyUtil = require("util.notifyutil")
local StringUtil = require("util.stringutil")
local KindleFetchSettings = require("settings.settings")
local CoverCache = require("cache.covercache")
local CoverPlaceholder = require("ui.coverplaceholder")
local ScreenSize = require("ui.screensize")
local Guard = require("util.guard")
local SecondTap = require("ui.secondtap")
local T = require("ffi/util").template
local _ = require("gettext")

local DownloadPrompt = {}
DownloadPrompt.__index = DownloadPrompt

-- how wide the prompt's contents are, where the screen is as wide as that, how narrow they get, and with a cover
local CONTENT_WIDTH = Screen:scaleBySize(380)
local MIN_CONTENT_WIDTH = Screen:scaleBySize(190)
local MIN_WIDTH_WITH_COVER = Screen:scaleBySize(280)
-- in the shape of most covers, leaving the rest of the width for the book's details
local COVER_HEIGHT = Screen:scaleBySize(192)
local COVER_WIDTH = math.floor(COVER_HEIGHT * 2 / 3)
-- the title and the book's details in black, the rest in greys that are still dark enough to read on e-ink (#3)
local AUTHOR_COLOR = Blitbuffer.COLOR_GRAY_4
local LABEL_COLOR = Blitbuffer.COLOR_GRAY_6
-- the most lines a long title, authors and the name it's saved as can take, so the prompt always fits on the screen
local TITLE_MAX_LINES = 4
local AUTHOR_MAX_LINES = 2
local FILENAME_MAX_LINES = 2
local TITLE_FACE = Font:getFace("cfont", 20)
local AUTHOR_FACE = Font:getFace("cfont", 17)
local DETAIL_FACE = Font:getFace("cfont", 15)
local LABEL_FACE = Font:getFace("cfont", 14)

-- have Back, on devices with one, call close
local function closeOnBack(container, close)
    if Device:hasKeys() then
        container.key_events = container.key_events or {}
        container.key_events.Close = { { Device.input.group.Back } }
    end
    function container.onClose()
        close()
        return true
    end
end

-- so that a second tap on what opened something doesn't land on what's opened
local function ignoreSecondTap()
    Device.input:inhibitInputUntil(true)
end

-- on_download is called with the path chosen, and on_read, where given, with a book's that's there already
-- missing_folder, where given, is one that can't be found, which filepath is instead of
function DownloadPrompt.new(book, filepath, on_download, on_read, missing_folder)
    local self = setmetatable({}, DownloadPrompt)

    LogUtil.debug("params given to DownloadPrompt", book.title, filepath)

    self.book = book
    self.filepath = filepath
    self.on_download = on_download
    self.on_read = on_read
    self.missing_folder = missing_folder
    self.fullscreen_cover_shown = false

    -- wrap everything to handle outside taps
    local parent_ref = self
    -- (with keys to move between what can be tapped, see layOutKeys)
    self.outer_container = FocusManager:new {}
    function self.outer_container.onTapOutside(__, __, ges)
        if ges.pos:notIntersectWith(parent_ref.frame.dimen) then
            parent_ref:close()
            SecondTap.ignore()
            return true
        end
        return false
    end
    closeOnBack(self.outer_container, function()
        self:close()
    end)
    -- show the cover or drop its placeholder once it's done, not on other books'; errors are only logged (see Guard)
    self.outer_container.onKindleFetchCoversDownloaded = Guard.wrap("showing the book's cover", function()
        if parent_ref:coverState() ~= parent_ref.cover_state then
            parent_ref:refreshCover()
        end
    end, Guard.quiet)
    -- laid out for the screen's new size, as in Android's split screen, along with the cover over it
    ScreenSize.onResize(self.outer_container, "laying the prompt out for the screen's new size", function()
        parent_ref:build()
        if parent_ref.fullscreen_cover_shown then
            parent_ref:closeFullscreenCover()
            parent_ref:showFullscreenCover()
        end
        UIManager:setDirty("all", "ui")
    end)

    self:build()
    return self
end

-- lay the prompt out in the middle of the screen, as it is now
function DownloadPrompt:build()
    local screen_size = Geom:new {
        w = Screen:getWidth(),
        h = Screen:getHeight(),
    }
    local room = screen_size.w - 2 * (Size.padding.large + Size.border.window)
    self.content_width = math.max(MIN_CONTENT_WIDTH, math.min(CONTENT_WIDTH, room))
    self.outer_container.dimen = screen_size
    self.outer_container.ges_events = {
        TapOutside = {
            GestureRange:new {
                ges = "tap",
                range = screen_size,
            },
        },
    }

    self:buildCover()
    self:buildPathButton()
    self:buildButtons()

    self.body = FrameContainer:new {
        bordersize = 0,
        padding = Size.padding.large,
        self:buildContent(),
    }

    self.frame = FrameContainer:new {
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        radius = Size.radius.window,
        padding = 0,
        self:layOut(),
    }

    self.container = CenterContainer:new {
        dimen = screen_size:copy(),
        self.frame,
    }
    self.outer_container[1] = self.container
    self:layOutKeys()
end

-- what keys move between, on devices with them: the cover, the folder and the buttons, starting from the first of these
function DownloadPrompt:layOutKeys()
    if not Device:hasDPad() then
        return
    end
    local manager = self.outer_container
    local layout = { { self.path_widget }, self.button_table.buttons_layout[1] }
    if self.cover_container then
        table.insert(layout, 1, { self.cover_container })
    end
    -- the same one as before, counted from the last, as the cover can come later, unless it's gone
    local x, y = 1, #layout
    if manager.layout then
        y = math.max(1, #layout - (#manager.layout - manager.selected.y))
        x = layout[y][manager.selected.x] and manager.selected.x or 1
    end
    manager.layout, manager.selected = layout, { x = x, y = y }
    -- (which moves between them, rather than the buttons doing it too)
    self.button_table.layout = nil
    for __, row in ipairs(layout) do
        for __, item in ipairs(row) do
            item:handleEvent(Event:new("Unfocus"))
        end
    end
    layout[y][x]:handleEvent(Event:new("Focus"))
end

-- the book's details over the buttons, laid out again once either changes, as a group keeps the sizes it was given
function DownloadPrompt:layOut()
    return VerticalGroup:new {
        align = "left",
        self.body,
        self.button_table,
    }
end

-- the buttons along the bottom, as in KOReader's own dialogs, with reading the book where it's in the folder already
function DownloadPrompt:buildButtons()
    local is_there = FileUtil.isValidFile(self.filepath)
    local buttons = {
        {
            text = _("Cancel"),
            id = "cancel",
            callback = function()
                self:close()
                SecondTap.ignore()
            end,
        },
        {
            text = is_there and _("Download again") or _("Download"),
            id = "download",
            callback = function()
                self:download()
            end,
        },
    }
    if is_there and self.on_read then
        table.insert(buttons, {
            text = _("Read now"),
            id = "read",
            callback = function()
                self:close()
                self.on_read(self.filepath)
            end,
        })
    end
    self.button_table = ButtonTable:new {
        width = self.content_width + Size.padding.large * 2,
        zero_sep = true,
        show_parent = self.outer_container,
        buttons = { buttons },
    }
end

function DownloadPrompt:download()
    self:close()
    -- (as something may be asked before its progress shows, such as turning on Wi-Fi)
    Device.input:inhibitInputUntil(0.3)

    if self.on_download then
        self.on_download(self.filepath)
    end
end

-- the full-size cover once downloaded (after it was first enlarged), otherwise the thumbnail from the search results
function DownloadPrompt:coverFile()
    return CoverCache:getFullSize(self.book) or CoverCache:get(self.book.id)
end

-- which of its covers the book has, and which are still coming, to tell when that has changed
function DownloadPrompt:coverState()
    return string.format(
        "%s|%s|%s",
        tostring(self:coverFile()),
        tostring(CoverCache:isComing(self.book)),
        tostring(CoverCache:isFullSizeComing(self.book))
    )
end

-- the book's cover (which can be tapped to show it fullscreen), a placeholder while it downloads, or nothing, as with
-- covers turned off, or no room for it
function DownloadPrompt:buildCover()
    self.cover = nil
    self.cover_container = nil
    self.cover_state = self:coverState()
    if not KindleFetchSettings:getShowBookCovers() or self.content_width < MIN_WIDTH_WITH_COVER then
        return
    end

    local cover_file = self:coverFile()
    if cover_file then
        local cover_image = ImageWidget:new {
            file = cover_file,
            width = COVER_WIDTH,
            height = COVER_HEIGHT,
            scale_factor = 0,
            alpha = true,
        }

        -- make cover tappable for fullscreen
        local parent_ref = self
        self.cover_container = InputContainer:new {}
        self.cover_container.dimen = Geom:new {
            w = COVER_WIDTH,
            h = COVER_HEIGHT,
        }
        self.cover_container.ges_events = {
            TapCover = {
                GestureRange:new {
                    ges = "tap",
                    range = self.cover_container.dimen,
                },
            },
        }
        function self.cover_container:onTapCover()
            parent_ref:toggleFullscreenCover()
            return true
        end
        self.cover_container[1] = FrameContainer:new {
            bordersize = 0,
            padding = 0,
            focusable = true,
            focus_inner_border = true,
            CenterContainer:new {
                dimen = Geom:new {
                    w = COVER_WIDTH,
                    h = COVER_HEIGHT,
                },
                cover_image,
            },
        }
        self.cover = self.cover_container
    elseif CoverCache:isComing(self.book) then
        self.cover = CoverPlaceholder.new(COVER_WIDTH, COVER_HEIGHT)
    end
end

function DownloadPrompt:refreshCover()
    self:buildCover()
    self.body[1] = self:buildContent()
    self:layOutKeys()
    UIManager:setDirty(self.outer_container, function()
        return "ui", self.frame.dimen
    end)

    -- stop saying the full-size cover is loading once it's arrived, or couldn't be downloaded
    if not CoverCache:isFullSizeComing(self.book) then
        self:closeLoadingNotice()
    end

    -- show the full-size cover fullscreen too, if it arrived while the thumbnail was showing
    if self.fullscreen_cover_shown and self.fullscreen_file ~= self:coverFile() then
        self:closeFullscreenCover()
        self:showFullscreenCover()
    end
end

-- a label of KOReader's own book information without its colon, as "Language" alone is its menu for the interface's
local function labelOf(text)
    return (text:gsub("[%s\194\160]*:%s*$", ""):gsub("%s*：%s*$", ""))
end

-- the book's details that it has, as label and value pairs
function DownloadPrompt:details()
    local book = self.book
    local details = {}
    local function add(label, value)
        if value and value ~= "" then
            table.insert(details, { label, value })
        end
    end

    add(labelOf(_("Format:")), StringUtil.joinDetails(book.file_type and book.file_type:upper(), book.file_size))
    add(labelOf(_("Language:")), book.language)
    add(_("Year"), book.year)
    add(_("Type"), book.book_type)
    return details
end

-- the book's details in two columns, their labels in grey
function DownloadPrompt:buildDetails(width)
    local details = self:details()

    local label_width = 0
    for __, detail in ipairs(details) do
        local label = TextWidget:new {
            text = detail[1],
            face = LABEL_FACE,
        }
        label_width = math.max(label_width, label:getSize().w)
        label:free()
    end
    local gap = Size.padding.large

    local rows = VerticalGroup:new {
        align = "left",
    }
    for i, detail in ipairs(details) do
        if i > 1 then
            table.insert(
                rows,
                VerticalSpan:new {
                    width = Size.padding.small,
                }
            )
        end
        table.insert(
            rows,
            HorizontalGroup:new {
                align = "center",
                TextBoxWidget:new {
                    width = label_width + Size.padding.small,
                    face = LABEL_FACE,
                    text = detail[1],
                    fgcolor = LABEL_COLOR,
                },
                HorizontalSpan:new {
                    width = gap,
                },
                TextBoxWidget:new {
                    width = width - label_width - Size.padding.small - gap,
                    face = DETAIL_FACE,
                    text = detail[2],
                    fgcolor = Blitbuffer.COLOR_BLACK,
                },
            }
        )
    end
    return rows
end

-- text over as many lines as it needs, up to max_lines, ending in an ellipsis if there's more of it than that, or for a
-- title, in its volume's number (see StringUtil.cutTitle)
local function wrappedText(max_lines, options)
    if options.title then
        options.text = BD.auto(StringUtil.cutTitle(options.title, function(title)
            local widget = TextBoxWidget:new {
                width = options.width,
                face = options.face,
                text = BD.auto(title),
                bold = options.bold,
            }
            local fits = widget:getVisLineCount() <= max_lines
            widget:free()
            return fits
        end, true))
    end
    local function build(height)
        return TextBoxWidget:new {
            width = options.width,
            face = options.face,
            text = options.text,
            bold = options.bold,
            fgcolor = options.fgcolor,
            height = height,
            height_adjust = height and true or nil,
            height_overflow_show_ellipsis = height and true or nil,
        }
    end

    local widget = build()
    if widget:getVisLineCount() > max_lines then
        local height = widget:getLineHeight() * max_lines
        widget:free()
        widget = build(height)
    end
    return widget
end

function DownloadPrompt:buildContent()
    -- the book's details take the whole width when there's no cover
    local text_width = self.content_width
    if self.cover then
        text_width = text_width - COVER_WIDTH - Size.padding.large
    end

    self.title = wrappedText(TITLE_MAX_LINES, {
        width = text_width,
        face = TITLE_FACE,
        title = self.book.display_title or "",
        bold = true,
    })

    self.author = wrappedText(AUTHOR_MAX_LINES, {
        width = text_width,
        face = AUTHOR_FACE,
        text = BD.auto(self.book.authors or ""),
        fgcolor = AUTHOR_COLOR,
    })

    self.details_group = self:buildDetails(text_width)

    local about = VerticalGroup:new {
        align = "left",
        self.title,
        VerticalSpan:new {
            width = Size.padding.small,
        },
        self.author,
        VerticalSpan:new {
            width = Size.padding.large,
        },
        self.details_group,
    }

    self.header = about
    if self.cover then
        self.header = HorizontalGroup:new {
            align = "top",
            self.cover,
            HorizontalSpan:new {
                width = Size.padding.large,
            },
            about,
        }
    end

    -- the name it's saved as, on its own, as a long folder would leave no room for it beside it
    self.filename_widget = wrappedText(FILENAME_MAX_LINES, {
        width = self.content_width,
        face = DETAIL_FACE,
        text = BD.filename(self:filename()),
        fgcolor = Blitbuffer.COLOR_BLACK,
    })

    return VerticalGroup:new {
        align = "left",
        self.header,
        VerticalSpan:new {
            width = Size.padding.large * 2,
        },
        TextBoxWidget:new {
            width = self.content_width,
            face = LABEL_FACE,
            text = self:folderLabel(),
            fgcolor = self:missingFolder() and Blitbuffer.COLOR_BLACK or LABEL_COLOR,
        },
        VerticalSpan:new {
            width = Size.padding.small,
        },
        self.path_widget,
        VerticalSpan:new {
            width = Size.padding.small,
        },
        self.filename_widget,
    }
end

-- the folder the book is saved in, and the name it's saved as
function DownloadPrompt:folder()
    local folder = self.filepath:match("^(.*)/[^/]*$")
    return folder ~= "" and folder or "/"
end
function DownloadPrompt:filename()
    return self.filepath:match("([^/]+)$") or ""
end

-- what's said above the folder, and why it isn't the one chosen, here or in the settings, where that can't be found
function DownloadPrompt:missingFolder()
    return self:folder() == KindleFetchSettings:getDownloadDir()
            and (self.missing_folder or KindleFetchSettings:getMissingDownloadDir())
        or nil
end
function DownloadPrompt:folderLabel()
    local missing_folder = self:missingFolder()
    if missing_folder then
        return T(_("%1 can't be found, so download to"), BD.dirpath(missing_folder))
    end
    return _("Download to")
end

-- the folder the book is downloaded to, which can be tapped to choose another
function DownloadPrompt:buildPathButton()
    self.path_widget = Button:new {
        text = BD.dirpath(self:folder()),
        callback = function()
            self:choosePath()
        end,
        text_font_size = 16,
        text_font_bold = false,
        avoid_text_truncation = false,
        bordersize = Size.border.thin,
        radius = Size.radius.button,
        padding = Size.padding.default,
        width = self.content_width,
        max_width = self.content_width,
    }
    -- a long one is cut short at its start, as its end says more, which KOReader's buttons can't be asked for
    local label = self.path_widget.label_widget
    label.truncate_left = true
    label:free()
end

function DownloadPrompt:choosePath()
    DownloadMgr:new {
        title = _("Choose download folder"),
        onConfirm = function(dir)
            -- (keeping the folder it was, which can be)
            local ok, err = FileUtil.checkWritableDir(dir)
            if not ok then
                LogUtil.warn("not downloading to", dir, "as", err)
                NotifyUtil.error(T(_("Books can't be downloaded to %1: %2"), BD.dirpath(dir), err))
                return
            end
            -- named safely for that folder's file system too, as a FAT card's names can't have all that others' can
            local name = self.book.title and self.book.file_type and self.book.title .. "." .. self.book.file_type
            self.filepath = dir .. "/" .. (name and util.getSafeFilename(name, dir) or self:filename())

            -- recreate the button rather than setting its text, which keeps the old text's size
            self:buildPathButton()
            self.body[1]:free()
            self.body[1] = self:buildContent()
            -- which may have the book already, or not, unlike the one before
            self:buildButtons()
            self.frame[1] = self:layOut()
            self:layOutKeys()

            -- where it is and was, with what was behind it, as it may be smaller now (which KOReader only sees afresh)
            local was = self.frame.dimen
            self.frame.dimen = nil
            UIManager:setDirty("all", function()
                return "ui", was and was:combine(self.frame.dimen) or self.frame.dimen
            end)
            UIManager:forceRePaint()
        end,
    }:chooseDir()
end

function DownloadPrompt:toggleFullscreenCover()
    if self.fullscreen_cover_shown then
        self:closeFullscreenCover()
    else
        self:showFullscreenCover()
    end
end

function DownloadPrompt:showFullscreenCover()
    local cover_file = self:coverFile()
    if not cover_file then
        return
    end

    self.fullscreen_cover_shown = true
    self.fullscreen_file = cover_file
    -- only get the full-size cover once wanted, with the thumbnail till it arrives or fails, as it may have already
    CoverCache:downloadFullSize(self.book)
    local loading_full_size = CoverCache:isFullSizeComing(self.book)

    local fullscreen_image = ImageWidget:new {
        file = cover_file,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        scale_factor = 0,
        alpha = true,
    }

    self.fullscreen_frame = FrameContainer:new {
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        CenterContainer:new {
            dimen = Geom:new {
                w = Screen:getWidth(),
                h = Screen:getHeight(),
            },
            fullscreen_image,
        },
    }

    local parent_ref = self
    self.fullscreen_container = InputContainer:new {}
    self.fullscreen_container.dimen = Geom:new {
        w = Screen:getWidth(),
        h = Screen:getHeight(),
    }
    self.fullscreen_container.ges_events = {
        TapClose = {
            GestureRange:new {
                ges = "tap",
                range = self.fullscreen_container.dimen,
            },
        },
    }
    function self.fullscreen_container:onTapClose()
        parent_ref:closeFullscreenCover()
        SecondTap.ignore()
        return true
    end
    closeOnBack(self.fullscreen_container, function()
        self:closeFullscreenCover()
    end)
    self.fullscreen_container[1] = self.fullscreen_frame

    UIManager:show(self.fullscreen_container)
    UIManager:setDirty(self.fullscreen_container, "full")
    ignoreSecondTap()
    -- over the thumbnail until the full-size cover arrives, unlike other notices, so it's clear something's happening
    if loading_full_size then
        self.loading_notice = Notification:new {
            text = _("Loading full-size cover..."),
            timeout = false,
        }
        UIManager:show(self.loading_notice)
    end
end

function DownloadPrompt:closeLoadingNotice()
    if self.loading_notice then
        UIManager:close(self.loading_notice)
        self.loading_notice = nil
    end
end

function DownloadPrompt:closeFullscreenCover()
    if not self.fullscreen_cover_shown then
        return
    end

    self.fullscreen_cover_shown = false
    self:closeLoadingNotice()
    UIManager:close(self.fullscreen_container)
    UIManager:setDirty(self.fullscreen_container, "full")
end

-- only the part of the screen the prompt takes up is refreshed, as KOReader's own dialogs do
function DownloadPrompt:show()
    UIManager:show(self.outer_container)
    UIManager:setDirty(self.outer_container, function()
        return "ui", self.frame.dimen
    end)
    ignoreSecondTap()
end

function DownloadPrompt:close()
    if self.fullscreen_cover_shown then
        self:closeFullscreenCover()
    end
    UIManager:close(self.outer_container)
    UIManager:setDirty(nil, function()
        return "ui", self.frame.dimen
    end)
end

return DownloadPrompt
