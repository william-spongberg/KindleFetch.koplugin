local Menu = require("ui/widget/menu")
local Font = require("ui/font")
local Size = require("ui/size")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local CenterContainer = require("ui/widget/container/centercontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local InputContainer = require("ui/widget/container/inputcontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local HorizontalSpan = require("ui/widget/horizontalspan")
local TextBoxWidget = require("ui/widget/textboxwidget")
local BD = require("ui/bidi")
local ImageWidget = require("ui/widget/imagewidget")
local Blitbuffer = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local StringUtil = require("util.stringutil")
local Device = require("device")
local Event = require("ui/event")
local Screen = Device.screen
local TextWidget = require("ui/widget/textwidget")
local CoverCache = require("cache.covercache")
local CoverPlaceholder = require("ui.coverplaceholder")
local partlyBold = require("ui.partlybold")
local KindleFetchSettings = require("settings.settings")
local LogUtil = require("util.logutil")
local Guard = require("util.guard")
local _ = require("gettext")

-- the least room each row takes up, which is enough for a book's text with its details on two lines
local MIN_ROW_HEIGHT = Screen:scaleBySize(100)

-- its year, language, type, format and size, and the site it was found on, where given
local function formatBookDetails(book, site)
    return StringUtil.joinDetails(book.year, book.language, book.book_type, book.file_type, book.file_size, site)
end

-- a title that's too wide for one line of width cut short, though not of a volume's number (see StringUtil.cutTitle)
local function cutTitle(title, face, width)
    return StringUtil.cutTitle(title, function(text)
        local widget = TextWidget:new { face = face, text = BD.auto(text), bold = true }
        local fits = widget:getSize().w <= width
        widget:free()
        return fits
    end, true)
end

local BookMenuItem = InputContainer:extend {}

function BookMenuItem:init()
    self.ges_events = {
        TapSelect = { GestureRange:new {
            ges = "tap",
            range = self.dimen,
        } },
    }
end

function BookMenuItem:onTapSelect(arg, ges)
    if not self[1].dimen then
        return
    end

    if G_reader_settings:isFalse("flash_ui") then
        self.menu:onMenuSelect(self.entry)
    else
        self[1].invert = true
        UIManager:widgetInvert(self[1], self[1].dimen.x, self[1].dimen.y)
        UIManager:setDirty(nil, "fast", self[1].dimen)
        UIManager:forceRePaint()
        UIManager:yieldToEPDC()

        self[1].invert = false
        UIManager:widgetInvert(self[1], self[1].dimen.x, self[1].dimen.y)
        UIManager:setDirty(nil, "ui", self[1].dimen)

        self.menu:onMenuSelect(self.entry)
        UIManager:forceRePaint()
    end
    return true
end

-- a border around the row the arrow keys are on, as KOReader draws a line under it in its own menus (see FocusManager)
function BookMenuItem:onFocus()
    self[1].inner_bordersize = Size.border.window
    return true
end
function BookMenuItem:onUnfocus()
    self[1].inner_bordersize = 0
    return true
end

-- optional is_downloaded says if a book's downloaded already, and source_name its site, where books are from several
local BookMenu = Menu:extend {}

-- whether KOReader's menu has what laying out covers needs (see updateItems): older versions' results were blank
function BookMenu.isSupported()
    return Menu.setupItemHeights ~= nil
        and Menu._recalculateDimen ~= nil
        and Menu.updatePageInfo ~= nil
        and Menu.mergeTitleBarIntoLayout ~= nil
end

function BookMenu:onMenuSelect(entry)
    if entry and entry.callback then
        return entry.callback()
    end
    return true
end

-- a book's row, and whether its cover is yet to arrive
function BookMenu:createBookItemWidget(book, row_height)
    local cover_height = row_height - 2 * Size.padding.small
    local cover_width = math.floor(cover_height * 2 / 3)
    -- cover image, a placeholder while it downloads, or nothing if there isn't one or covers are turned off
    local cover_widget
    local cover_awaited = false
    local show_covers = KindleFetchSettings:getShowBookCovers()
    if show_covers and CoverCache:cacheExists(book.id) then
        cover_widget = ImageWidget:new {
            file = CoverCache:get(book.id),
            width = cover_width,
            height = cover_height,
            scale_factor = 0,
            alpha = true,
        }
    elseif show_covers and CoverCache:isComing(book) then
        cover_widget = CoverPlaceholder.new(cover_width, cover_height)
        cover_awaited = true
    end

    -- the room there is for text beside the cover
    local text_width = (self.inner_dimen or self.dimen).w - 2 * Size.padding.default - Size.padding.large
    if cover_widget then
        text_width = text_width - cover_width
    end

    -- title, on one line, ending in an ellipsis if there isn't room for it all (and read in its own direction, rather
    -- than that of KOReader's language)
    local title_face = Font:getFace("cfont", 18)
    local title_widget = TextWidget:new {
        max_width = text_width,
        face = title_face,
        text = BD.auto(cutTitle(book.display_title or "", title_face, text_width)),
        bold = true,
    }

    -- authors, likewise
    local author_widget = TextWidget:new {
        max_width = text_width,
        face = Font:getFace("cfont", 15),
        text = BD.auto(book.authors or ""),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    -- book details (year, language, type, format, size), then Downloaded in bold where it is (see is_downloaded)
    local details = formatBookDetails(book, self.source_name and self.source_name(book))
    details = details ~= "" and BD.auto(details) or ""
    if self.is_downloaded and self.is_downloaded(book) then
        details = partlyBold(details ~= "" and details .. " · " or "", _("Downloaded"), "")
    end
    -- wrapping in the room beside the cover, rather than running off the edge of the screen
    local details_widget = TextBoxWidget:new {
        width = text_width,
        face = Font:getFace("cfont", 14),
        text = details,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    -- main content group, left-aligned as the title and authors are only as wide as their text
    local content_group = VerticalGroup:new {
        align = "left",
        title_widget,
        VerticalSpan:new {
            width = Size.padding.small,
        },
        author_widget,
        VerticalSpan:new {
            width = Size.padding.small,
        },
        details_widget,
    }

    -- combine cover and content horizontally
    local book_item = HorizontalGroup:new {
        HorizontalSpan:new {
            width = cover_widget and Size.padding.default or Size.padding.default + Size.padding.large,
        },
    }
    if cover_widget then
        table.insert(
            book_item,
            CenterContainer:new {
                dimen = Geom:new {
                    w = cover_width,
                    h = cover_height,
                },
                cover_widget,
            }
        )
        table.insert(
            book_item,
            HorizontalSpan:new {
                width = Size.padding.large,
            }
        )
    end
    table.insert(book_item, content_group)

    -- wrap in frame, as tall as the row
    return FrameContainer:new {
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        LeftContainer:new {
            dimen = Geom:new {
                w = (self.inner_dimen or self.dimen).w,
                h = row_height,
            },
            book_item,
        },
    },
        cover_awaited
end

function BookMenu:onGotoPage(page)
    -- call Menu's own
    local result = Menu.onGotoPage(self, page)

    -- and say the page changed
    if self.onPageChange then
        self.onPageChange(page)
    end

    return result
end

function BookMenu:getRowsPerPage()
    return math.max(1, math.floor(self.available_height / MIN_ROW_HEIGHT))
end

function BookMenu:setupItemHeights()
    if #self.item_table == 0 then
        self.page_items = { {} }
        return
    end

    self.page_items = {}
    local items = {}
    local rows_per_page = self:getRowsPerPage()
    -- filling the page, rather than leaving a blank strip beneath them
    local row_height = math.floor(self.available_height / rows_per_page)

    for i = 1, #self.item_table do
        local item = self.item_table[i]
        item.height = row_height

        table.insert(items, i)

        if #items == rows_per_page then
            table.insert(self.page_items, items)
            items = {}
        end
    end

    -- the items left over make the last page
    if #items > 0 then
        table.insert(self.page_items, items)
    end
end

function BookMenu:updateItems(select_number, no_recalculate_dimen)
    local old_dimen = self.dimen and self.dimen:copy()
    self.layout = {}
    self.item_group:clear()
    self.page_info:resetLayout()
    self.return_button:resetLayout()
    self.content_group:resetLayout()
    self:_recalculateDimen(no_recalculate_dimen)

    if not self.page_items or not self.page_items[self.page] then
        return
    end

    local items_nb = #self.page_items[self.page]

    for idx = 1, items_nb do
        local index = self.page_items[self.page][idx]
        local item = self.item_table[index]
        if item == nil then
            break
        end

        item.idx = index

        if index == self.itemnumber then
            select_number = idx
        end

        local item_widget, cover_awaited
        if item.book then
            item_widget, cover_awaited = self:createBookItemWidget(item.book, item.height)
        elseif item.text then
            local text_widget = TextWidget:new {
                text = item.text,
                face = Font:getFace("cfont", 20),
                bold = true,
                max_width = self.inner_dimen.w - 2 * Size.padding.large,
            }

            item_widget = FrameContainer:new {
                background = Blitbuffer.COLOR_WHITE,
                bordersize = 0,
                padding = 0,
                CenterContainer:new {
                    dimen = Geom:new {
                        w = self.inner_dimen.w,
                        h = item.height,
                    },
                    text_widget,
                },
            }
        end

        if item_widget then
            local menu_item = BookMenuItem:new {
                menu = self,
                entry = item,
                -- so it's drawn again once that arrives
                cover_awaited = cover_awaited,
                dimen = Geom:new {
                    w = self.inner_dimen.w,
                    h = item.height,
                },
                item_widget,
            }
            table.insert(self.item_group, menu_item)
            table.insert(self.layout, { menu_item })
        end
    end

    -- (as KOReader moves keys to a book without the title bar's second button hearing of it, which stayed black)
    if Device:hasDPad() and self.title_bar and self.title_bar.right_button then
        self.title_bar.right_button:handleEvent(Event:new("Unfocus"))
    end
    self:updatePageInfo(select_number)
    self:mergeTitleBarIntoLayout()

    UIManager:setDirty(self.show_parent, function()
        local refresh_dimen = old_dimen and old_dimen:combine(self.dimen) or self.dimen
        return "ui", refresh_dimen
    end)
end

-- the books on a page whose covers are yet to be downloaded
function BookMenu:booksWithoutCovers(page)
    local rows_per_page = self:getRowsPerPage()
    local start_idx = (page - 1) * rows_per_page + 1
    local end_idx = math.min(start_idx + rows_per_page - 1, #self.item_table)

    local books = {}
    for idx = start_idx, end_idx do
        local item = self.item_table[idx]
        if item and item.book and item.book.image_url and not CoverCache:cacheExists(item.book.id) then
            table.insert(books, item.book)
        end
    end
    return books
end

function BookMenu:loadCoversForPage(current_page)
    local rows_per_page = self:getRowsPerPage()

    -- once this page has its covers, get the next page's, so they're there by the time it's turned to
    local function loadNextPage()
        -- unless another page has been turned to since, which gets its own, or the books have been closed
        if self.page ~= current_page or self.closed then
            return
        end
        local next_books = self:booksWithoutCovers(current_page + 1)
        if #next_books > 0 then
            LogUtil.debug("downloading", #next_books, "covers for the next page")
            CoverCache:downloadMultiple(next_books, rows_per_page)
        end
    end

    local books_to_download = self:booksWithoutCovers(current_page)
    if #books_to_download > 0 then
        -- download all at once in parallel, in the background
        LogUtil.debug("downloading", #books_to_download, "covers in parallel")
        if CoverCache:downloadMultiple(books_to_download, rows_per_page, loadNextPage) then
            return
        end
    end
    -- there was nothing to download for this page (or it's downloading already)
    loadNextPage()
end

function BookMenu:onCloseWidget()
    self.closed = true
    return Menu.onCloseWidget(self)
end

-- redraw only the rows whose covers have arrived or been given up on, not the page; errors are only logged (see Guard)
BookMenu.onKindleFetchCoversDownloaded = Guard.wrap("showing the covers that arrived", function(self)
    local redrawn
    for __, row in ipairs(self.item_group) do
        if row.cover_awaited and not CoverCache:isComing(row.entry.book) then
            local focus_border = row[1].inner_bordersize
            row[1]:free()
            row[1], row.cover_awaited = self:createBookItemWidget(row.entry.book, row.entry.height)
            row[1].inner_bordersize = focus_border
            redrawn = redrawn and redrawn:combine(row.dimen) or row.dimen
        end
    end
    if redrawn then
        UIManager:setDirty(self.show_parent, function()
            return "ui", redrawn
        end)
    end
end, Guard.quiet)

return BookMenu
