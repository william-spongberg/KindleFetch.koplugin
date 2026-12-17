local util = require("util")
local LogUtil = require("util.logutil")
local TorrentMeta = require("util.torrentmeta")
local TorrentFiles = require("util.torrentfiles")
local TorrentIndex = require("util.torrentindex")
local TorrentDownload = require("util.torrentdownload")
local LanguageCodes = require("util.languagecodes")
local KindleFetchSettings = require("settings.settings")
local TorrentTransport = require("util.torrenttransport")
local Errors = require("util.errors")
local Site = require("api.site")
local Book = require("api.book")

-- searches a torrent seeded from the user's own computer, added as a library (see Libraries): its files are its books,
-- searched on the device from the torrent's metainfo, so without a connection, and named by its folders, or by the
-- metadata imported for it where there is some (see TorrentIndex)
local TorrentSearch = Site:extend {
    -- as it's searched on the device anyway, and its books change with each torrent
    SAVES_SEARCHES = false,
    SCOPES = { "title", "author" },
}

-- how many books a page of results has
TorrentSearch.PAGE_SIZE = 50
-- the settings' file types for those named otherwise: an AZW3 (KF8), which KOReader opens saved as an AZW
local FILE_TYPE_NAMES = { azw3 = "azw" }

-- the library's torrent, as source (see Libraries.source), from its name and info hash
function TorrentSearch.new(source, library)
    return setmetatable({
        NAME = library.name,
        SOURCE = source,
        library = library,
    }, TorrentSearch)
end

-- the file type of a file, by its extension, as the settings name it, e.g. "azw" for "Dune.AZW3", or nil
local function fileTypeOf(name)
    local extension = name:match("%.([%w]+)$")
    extension = extension and extension:lower()
    return extension and FILE_TYPE_NAMES[extension] or extension
end

-- the language as the settings name it (e.g. "English" for "en" or "eng"), or as it is where they don't
local function languageName(language)
    if not language then
        return nil
    end
    local found = LanguageCodes.find(language, KindleFetchSettings:getAvailableLanguages())
    return found and found.text or language
end

-- the files Calibre keeps beside each book, which aren't books, whatever file types are chosen
local CALIBRE_FILES = { ["cover.jpg"] = true, ["metadata.opf"] = true }

-- the title of the book in a folder Calibre keeps a book in, from its name, as Title (42), or nil where it isn't one
local function calibreTitle(folder)
    local title = folder and folder:match("^(.-) %(%d+%)$")
    return title ~= "" and title or nil
end

-- the title and author of the book a file's path is: from the folders Calibre keeps its books in, as
-- Author/Title (42)/Title - Author.epub, or else its name without its extension, with no author
function TorrentSearch.describe(path)
    local title = calibreTitle(path[#path - 1])
    if title and path[#path - 2] then
        return title, path[#path - 2]
    end
    local name = path[#path]
    return name:match("^(.+)%.[%w]+$") or name, nil
end

-- the book a file of the torrent is, or nil where it isn't one of the file types chosen, or is Calibre's own (its
-- cover or metadata), padding or hidden; as the index says (see TorrentIndex), where it knows of it
function TorrentSearch:bookOf(torrent, file, chosen, index)
    local path = file.path
    local known = index and index[file.index] or {}
    if file.pad or file.length == 0 or (CALIBRE_FILES[path[#path]] and calibreTitle(path[#path - 1])) then
        return nil
    end
    for __, part in ipairs(path) do
        if part:find("^%.") then
            return nil
        end
    end
    -- (an AACID has no extension, so the type is known from the index alone)
    local file_type = fileTypeOf(path[#path]) or (known.extension and fileTypeOf("." .. known.extension))
    if not (file_type and chosen[file_type]) then
        return nil
    end
    local title, authors = TorrentSearch.describe(path)
    if known.title then
        title, authors = known.title, known.author or authors
    end
    -- named after the torrent and the file's place in it, which a download is followed by (see Downloader)
    local id = torrent.info_hash .. "_" .. file.index
    return Book.new(self.SOURCE, {
        id = id,
        title = title,
        authors = authors,
        file_type = file_type,
        file_size = Book.formatSize(file.length),
        bytes = file.length,
        file_index = file.index,
        torrent_path = TorrentMeta.pathText(file),
        year = known.year,
        language = languageName(known.language),
    }, id)
end

-- whether each of the words is in the book's title or authors, as scope says, or its path, ignoring capitals
local function matches(book, words, scope)
    local text
    if scope == "title" then
        text = book.display_title
    elseif scope == "author" then
        text = book.authors
    else
        text = table.concat({ book.display_title, book.authors, book.torrent_path }, "\n")
    end
    text = util.stringLower(text)
    for __, word in ipairs(words) do
        if not text:find(word, 1, true) then
            return false
        end
    end
    return true
end

-- the books in the torrent the search finds, in the file types chosen, a page of them, as Site:search says
function TorrentSearch:fetchResults(search)
    local torrent, err = TorrentFiles.load(self.library.info_hash)
    if not torrent then
        return nil, err
    end
    local words = {}
    for word in util.stringLower(search.query):gmatch("%S+") do
        table.insert(words, word)
    end
    if #words == 0 then
        return {}, nil, nil, 0
    end
    local chosen = {}
    for __, file_type in ipairs(search.file_types) do
        chosen[file_type] = true
    end

    local found = {}
    local index = TorrentIndex.load(self.library.info_hash)
    for __, file in ipairs(torrent.files) do
        local book = self:bookOf(torrent, file, chosen, index)
        if book and matches(book, words, search.scope) then
            table.insert(found, book)
        end
    end
    local first = (search.page - 1) * TorrentSearch.PAGE_SIZE + 1
    local books = {}
    for i = first, math.min(#found, first + TorrentSearch.PAGE_SIZE - 1) do
        table.insert(books, found[i])
    end
    local next_page = #found >= first + TorrentSearch.PAGE_SIZE and search.page + 1 or nil
    self:logPage(search.page, #books, #books, next_page, #found)
    return books, nil, next_page, #books
end

-- the book's link (see TorrentTransport.link), then nil, nil and its size, as Site says
function TorrentSearch:findDownloadLink(book)
    LogUtil.info(
        string.format("downloading %q (%s) from %s, %d bytes", book.title, book.torrent_path, self.NAME, book.bytes)
    )
    return TorrentTransport.link(self.library.info_hash, book.file_index), nil, nil, { bytes = book.bytes }
end

-- its books are downloaded over BitTorrent, from the computers seeding it
function TorrentSearch:transport()
    return TorrentTransport.forLibrary(self.library)
end

-- what each of TorrentDownload's exit codes means, where it isn't what it means for curl
local FAILURES = {
    [TorrentDownload.UNREACHABLE] = Errors.TORRENT_UNREACHABLE,
    [TorrentDownload.STALLED] = Errors.TORRENT_STALLED,
    [TorrentDownload.DROPPED] = Errors.TORRENT_DROPPED,
    [TorrentDownload.WRONG_TORRENT] = Errors.TORRENT_NOT_SEEDED,
    [TorrentDownload.NOT_BITTORRENT] = Errors.TORRENT_NOT_BITTORRENT,
    [TorrentDownload.MISSING_PIECE] = Errors.TORRENT_MISSING_PIECE,
    [TorrentDownload.BAD_PIECES] = Errors.TORRENT_BAD_PIECES,
}

-- what each means where peers are found with the torrent's trackers too, so they aren't only the user's computer, and
-- one turning the torrent down (as those that require encryption do) says nothing of the user's
local PUBLIC_FAILURES = {
    [TorrentDownload.UNREACHABLE] = Errors.TORRENT_NO_PEERS,
    [TorrentDownload.WRONG_TORRENT] = Errors.TORRENT_NO_PEERS,
    [TorrentDownload.NOT_BITTORRENT] = Errors.TORRENT_NO_PEERS,
    [TorrentDownload.STALLED] = Errors.TORRENT_PEERS_BUSY,
    [TorrentDownload.DROPPED] = Errors.TORRENT_PEERS_DROPPED,
    [TorrentDownload.MISSING_PIECE] = Errors.TORRENT_NO_SEEDER,
    [TorrentDownload.BAD_PIECES] = Errors.TORRENT_PEERS_BAD_PIECES,
}

-- what went wrong for a download to end with the exit code (see TorrentDownload)
function TorrentSearch:explainDownloadFailure(exit_code)
    return self.library.trackers and PUBLIC_FAILURES[exit_code]
        or FAILURES[exit_code]
        or Site.explainDownloadFailure(self, exit_code)
end

return TorrentSearch
