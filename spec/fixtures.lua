-- HTML shaped like the pages the plugin scrapes, trimmed down to the parts its parsers rely on.

local fixtures = {}

-- the pages mirrors are looked up on (see UrlApi)
local LOOKUP_SITES = { "open-slum.org", "wikipedia.org" }
local SLUM_URL = "https://open-slum.org/status.json"
local LIBGEN_WIKIPEDIA_URL = "https://en.wikipedia.org/wiki/Library_Genesis"
local ZLIB_WIKIPEDIA_URL = "https://en.wikipedia.org/wiki/Z-Library"

-- the mirrors the pages list in specs, rather than those listed today, of which there may only be one
fixtures.LIBGEN_MIRRORS = { "libgen.first", "libgen.second", "libgen.third" }
fixtures.ZLIB_ADDRESSES = { "z-lib.first", "z-lib.second" }

local function isLookupPage(url)
    for _, site in ipairs(LOOKUP_SITES) do
        if url:find(site, 1, true) then
            return true
        end
    end
    return false
end

-- serves web.pages so specs don't contact the sites, unless web.live is set, with Open Slum and Wikipedia listing
-- the mirrors above; web.lookup_down takes both down, and web.slum_down only Open Slum
function fixtures.fakeWeb(helper)
    local web = {
        pages = {
            [SLUM_URL] = fixtures.slumStatus({ libgen = fixtures.LIBGEN_MIRRORS, zlibrary = fixtures.ZLIB_ADDRESSES }),
            [LIBGEN_WIKIPEDIA_URL] = fixtures.wikipediaLibgen(fixtures.LIBGEN_MIRRORS),
            [ZLIB_WIKIPEDIA_URL] = fixtures.wikipediaZlib(fixtures.ZLIB_ADDRESSES),
        },
        fetched = {},
        requests = {},
        scrapes = 0,
        lookup_down = false,
        slum_down = false,
    }
    helper.useLiveHttp()
    local HttpUtil = require("util.httputil")
    local fetchLive = HttpUtil.getBody
    -- live, with luasocket (see helper.useLiveHttp), whatever curl can do in the spec
    local function fetchWithLuasocket(url, opts)
        local CurlVersion = require("util.curlversion")
        local canFetch = CurlVersion.canFetch
        CurlVersion.canFetch = function()
            return false
        end
        local body, err, status = fetchLive(url, opts)
        CurlVersion.canFetch = canFetch
        return body, err, status
    end
    HttpUtil.getBody = function(url, opts)
        table.insert(web.fetched, url)
        opts = opts or {}
        table.insert(web.requests, { url = url, form = opts.form, cookies = opts.cookies, trusted = opts.trusted })
        if isLookupPage(url) then
            -- (saying what went wrong, when it's given)
            local down = web.lookup_down or (url:find("open-slum.org", 1, true) and web.slum_down)
            if down then
                return nil, type(down) == "string" and down or "could not resolve host"
            end
            web.scrapes = web.scrapes + 1
            if web.live then
                return fetchWithLuasocket(url)
            end
            -- or what gives the page, e.g. listing other mirrors once they've moved
            if type(web.pages[url]) == "function" then
                return web.pages[url]()
            elseif web.pages[url] then
                return web.pages[url]
            end
            return nil, "failed to connect to server"
        end
        if web.live then
            return fetchWithLuasocket(url, opts)
        end
        local page, err, status, final_url = web.pages[url], nil, nil, nil
        if type(page) == "function" then
            page, err, status, final_url = page(opts)
        end
        if page or err then
            return page, err, status, final_url
        end
        return nil, "failed to connect to server"
    end
    return web
end

-- what stands in for a cover, starting as a JPEG does (see FileCheck)
fixtures.JPEG = "\255\216\255\224jpeg"

-- how books of a few file types start (see FileCheck)
local BOOK_STARTS = {
    epub = "PK\3\4",
    pdf = "%PDF-1.7\n",
    mobi = string.rep("\0", 60) .. "BOOKMOBI",
}

-- and end
local BOOK_ENDS = {
    epub = "PK\5\6" .. string.rep("\0", 18),
    pdf = "%%EOF\n",
}

-- what stands in for a book of the file type, starting and ending as books in it do, as many bytes as given
function fixtures.bookFile(file_type, bytes)
    local start, ending = BOOK_STARTS[file_type] or "", BOOK_ENDS[file_type] or ""
    return (start .. string.rep("x", bytes - #start - #ending) .. ending):sub(1, bytes)
end

-- add a downloaded cover for the book with the id to the cover cache
function fixtures.cacheCover(helper, id)
    local CurlUtil = require("util.curlutil")
    local download = CurlUtil.download
    CurlUtil.download = function(_, path)
        helper.writeFile(path, fixtures.JPEG)
        return true
    end
    require("cache.covercache"):download(id, "https://covers.example/" .. id .. ".jpg")
    CurlUtil.download = download
end

-- look the mirrors up, then forget them so each spec starts without any cached
function fixtures.scrapeMirrors(web, getUrls, site)
    local mirrors = getUrls(require("api.urlapi"))
    assert(mirrors and #mirrors >= 2, "these specs need at least two " .. site .. " mirrors to be listed")
    require("cache.urlcache"):clear()
    web.fetched, web.scrapes = {}, 0
    return mirrors
end

-- Open Slum's status.json listing, for each library's id, the sites given, as { url, status } or just their names
-- (as up), e.g. { libgen = { "libgen.example" } }; with a section given, they're listed as Anna's download servers are
function fixtures.slumStatus(libraries)
    local sites = {}
    for id, listed in pairs(libraries) do
        local domains = {}
        for _, entry in ipairs(listed) do
            if type(entry) == "string" then
                entry = { url = "https://" .. entry, status = "UP" }
            end
            table.insert(domains, {
                id = id .. "." .. #domains,
                url = entry.url,
                section = entry.section,
                role = "supplementary",
                status = entry.status,
                display_status = entry.status,
            })
        end
        table.insert(sites, { id = id, name = id, health = "UP", domains = domains })
    end
    return require("dkjson").encode({ generated_at = "2026-12-04T03:11:46+00:00", sites = sites })
end

-- Wikipedia's Library Genesis page, listing the mirrors given
function fixtures.wikipediaLibgen(mirrors)
    local items = {}
    for _, mirror in ipairs(mirrors) do
        table.insert(items, "<li>" .. mirror .. "</li>")
    end
    return "<html><body><ul>" .. table.concat(items) .. "</ul></body></html>"
end

-- the website row of Wikipedia's Z-Library infobox, linking to the sites given and, as the real one does, Tor and I2P
function fixtures.wikipediaZlib(sites)
    local items = {}
    for _, site in ipairs(sites) do
        table.insert(
            items,
            '<li><a rel="mw:ExtLink nofollow" href="https://'
                .. site
                .. '/" class="external free">https://'
                .. site
                .. '/</a><sup class="reference"><a href="./Z-Library#cite_note-1">[1]</a></sup></li>'
        )
    end
    table.insert(
        items,
        "<li><span>bookszlibb74ugqojhzhg2a63w5i2atv5bqarulgczawnbmsb6s6qead.onion</span> (accessing via "
            .. '<a href="https://en.wikipedia.org/wiki/Tor_(network)">Tor</a>)</li>'
    )
    table.insert(
        items,
        '<li><a href="http://zlib24th6ptyb4ibzn3tj2cndqafs6rhm4ed4gruxztaaco35lka.b32.i2p">I2P</a></li>'
    )
    return '<html><body><table class="infobox vcard"><tbody><tr><th scope="row" class="infobox-label">Type of site</th>'
        .. '<td class="infobox-data">Shadow library</td></tr><tr><th scope="row" class="infobox-label">Website</th>'
        .. '<td class="infobox-data url"><div class="plainlist"><ul>'
        .. table.concat(items)
        .. "</ul></div></td></tr></tbody></table>"
        .. '<p>It was previously at <a href="https://z-lib.org/">z-lib.org</a>, until it was seized.</p></body></html>'
end

local function cell(value)
    return "<td>" .. (value or "") .. "</td>\n"
end

-- one row of Library Genesis' search results (index.php with covers=on), with the same markup as the real page
function fixtures.libgenRow(book)
    local tooltip = 'data-toggle="tooltip" data-placement="right" data-html="true" '
        .. 'title="Add/Edit : 2021-06-18/2021-10-17; ID: 6518940<br>'
        .. (book.title or "")
        .. '"'
    local title = ""
    if book.series and book.issue then
        -- comics link the series and the issue number before the title
        title = '<b><a href="series.php?id=164150">'
            .. book.series
            .. " </a><a "
            .. tooltip
            .. ' href="edition.php?id=317043"><i> '
            .. book.issue
            .. "</i></a></b><br>"
    elseif book.series then
        title = "<b>" .. book.series .. "</b><br>"
    end
    -- some comic issues leave the title out of the page, apart from the tooltips
    if book.title and not book.title_in_tooltip_only then
        title = title .. "<a " .. tooltip .. ' href="edition.php?id=317043">' .. book.title .. " <i></i></a>"
    end
    if book.isbn then
        title = title
            .. "<br><a "
            .. tooltip
            .. ' href="edition.php?id=317043"><i><font color="green"> '
            .. book.isbn
            .. "</font></a></i>"
    end
    title = title
        .. ' <nobr><span class="badge badge-primary"><a data-toggle="tooltip" data-placement="bottom" '
        .. 'data-html="true" title="'
        .. (book.book_type or "Book")
        .. '">b</a></span> '
        .. '<span class="badge badge-secondary"">f 6270247</span></nobr>'

    local cover = ""
    if book.cover then
        local style = "max-height:70px;max-width:150px;height:auto;width:auto;"
        cover = '<a href="edition.php?id=6270247"><img src="' .. book.cover .. '" style="' .. style .. '"></a>'
    end
    local mirrors = ""
    if book.md5 then
        local mirror_tooltip = 'data-toggle="tooltip" data-placement="bottom" data-html="true"'
        mirrors = "<a " .. mirror_tooltip .. ' title="libgen" href="/ads.php?md5=' .. book.md5 .. '">'
        mirrors = mirrors .. '<span class="badge badge-primary">1</span></a> '
        mirrors = mirrors
            .. "<a "
            .. mirror_tooltip
            .. ' title="Randombook" href="https://randombook.org/book/'
            .. book.md5
        mirrors = mirrors .. '"><span class="badge badge-primary">2</span></a>'
    end

    local cells = {
        cell(cover),
        cell(title),
        cell(book.authors),
        cell('<a href="publisher.php?id=17868">Ace</a>'),
        cell(book.year and ("<nobr>" .. book.year .. "</nobr>")),
        cell(book.language),
        cell("412"),
        cell(book.file_size and ('<nobr><a href="/file.php?id=6518940">' .. book.file_size .. "</a></nobr>")),
        cell(book.file_type),
        cell(mirrors),
    }
    if book.cells then
        cells = { unpack(cells, 1, book.cells) }
    end
    return "<tr>\n" .. table.concat(cells) .. "</tr>\n"
end

-- a page of Library Genesis' results, with pages and page for its paging script, which it leaves out for one page
function fixtures.libgenResults(books, pages, page)
    local rows = {}
    for _, book in ipairs(books) do
        table.insert(rows, fixtures.libgenRow(book))
    end
    local paginator = ""
    if pages then
        paginator = string.format(
            '<div style="text-align: center;" class="paginator" id="paginator_example_top"></div>'
                .. '<script type="text/javascript">paginator_example_top = new Paginator("paginator_example_top", '
                .. '%d, 25, %d, "/index.php?req=dune&res=100&curtab=f&order=&ordermode=desc&filesuns=all&page=" );'
                .. "</script>",
            pages,
            page or 1
        )
    end
    return "<html><head><title>Library Genesis</title></head><body>"
        .. paginator
        .. '<table class="table  table-striped" '
        .. 'id="tablelibgen"><thead><tr><th scope="col" class="first_col">Title</th></tr></thead><tbody>'
        .. table.concat(rows)
        .. "</tbody></table></body></html>"
end

-- Library Genesis' page with no results (as past its last): no table, only its style, but a tab counting the files
function fixtures.libgenNoResults(files)
    return "<html><head><title>Library Genesis</title><style>#tablelibgen td { margin: 0; }</style></head><body>"
        .. '<ul class="nav nav-tabs"><li class="nav-item"> <a class="nav-link active " '
        .. 'href="/index.php?req=dune&curtab=f">Files <span class="badge badge-primary">'
        .. (files or 0)
        .. "</span></a> </li></ul></body></html>"
end

-- Library Genesis' page for a search of only words too short or common, e.g. "a" or "the", with no tab counting files
function fixtures.libgenTooShort()
    return "<html><head><title>Library Genesis</title><style>#tablelibgen td { margin: 0; }</style></head><body>"
        .. '<ul class="nav nav-tabs "><div class="alert alert-danger" role="alert">The length of the search string '
        .. "must be greater than or equal to 1 characters</div> </ul></body></html>"
end

-- what Library Genesis' mirrors send in place of results (with HTTP 500) while very busy, word for word
fixtures.LIBGEN_BUSY = "\u{FEFF} Could not connect to the database 3306. User 'libgen_read' has exceeded the "
    .. "'max_user_connections' resource (current value: 300) <a href=''>Report an error</a>."

fixtures.DUNE = {
    md5 = "24778aacb1d0844950bf463c145b3d21",
    cover = "/fictioncovers/2509000/24778aacb1d0844950bf463c145b3d21_small.jpg",
    image_url = "https://covers.example/fictioncovers/24778aacb1d0844950bf463c145b3d21_small.jpg",
    series = "Dune Chronicles",
    title = "Dune (Dune Chronicles, Book 1)",
    authors = "Frank Herbert, ",
    year = "1990",
    language = "English",
    file_type = "epub",
    file_size = "1 MB",
}

fixtures.MESSIAH = {
    md5 = "f5a2858c141b73a63f56f164a79acee8",
    cover = "/fictioncovers/7791000/f5a2858c141b73a63f56f164a79acee8_small.jpg",
    title = "Dune Messiah",
    authors = "Frank Herbert",
    year = "1987",
    language = "English",
    file_type = "pdf",
    file_size = "3 MB",
}

-- Library Genesis' ads.php page links to get.php with a download key
function fixtures.libgenAds(md5)
    return [[<html><body><table id="main"><tr><td><a href="get.php?md5=]]
        .. md5
        .. [[&key=ABC123"><h2>GET</h2></a></td></tr></table></body></html>]]
end

-- Internet Archive's answer to a search (advancedsearch.php): the books as its docs, and how many there are in all
function fixtures.archiveResults(docs, total)
    return require("dkjson").encode({
        responseHeader = { status = 0 },
        response = {
            numFound = total or #docs,
            start = 0,
            docs = docs,
        },
    })
end

-- the list of the files in a book's folder on Internet Archive (metadata/<identifier>/files)
function fixtures.archiveFiles(files)
    return require("dkjson").encode({
        result = files,
    })
end

fixtures.ARCHIVE_EMMA = {
    identifier = "emma00aust",
    title = "Emma : a novel",
    creator = { "Austen, Jane, 1775-1817", "Thomson, Hugh" },
    year = 1816,
    language = "eng",
    format = { "Abbyy GZ", "DjVuTXT", "Djvu XML", "EPUB", "Item Tile", "Metadata", "Text PDF" },
}

-- the start of the picture Project Gutenberg's search gives recordings, and of the one it gives books
fixtures.GUTENBERG_RECORDING_ICON = "iVBORw0KGgoAAAANSUhEUgAAABYAAAAWCAYAAADEtGw7AAAABGdBTUEAAK/INwWK6QAAAA"
    .. "ZiS0dEAP8A/wD/oL2nkwAAAAlwSFlzAAAASAAAAEgARslrPgAABNtJREFUeNq1lUtsXFcZx3/n3HMfc+dhz9gZ221tx00ndjMpad"
    .. "00pkJASUBJhITaRm0WrYooRQJVapUNRSKqWFRiw2vRIIEEEhISDwkFdQGqgkhoQlqJGpOkSWgaT1rnMZ5x/Zj33Ln3nsPCuCBV1G"
fixtures.GUTENBERG_BOOK_ICON = "iVBORw0KGgoAAAANSUhEUgAAABYAAAAWCAYAAADEtGw7AAAABGdBTUEAAK/INwWK6QAAAB"
    .. "l0RVh0U29mdHdhcmUAQWRvYmUgSW1hZ2VSZWFkeXHJZTwAAATbSURBVHjaYvz//z8DDDBZzGVg/POP4R8LKwMrEyMDI8M/BmZODg"
    .. "ZGRkaG/x+/Mvzj4tBW15YvenNz14dn+5rrGVi4v4A1/vkKNwNmHkAAMTHgAoxA/Pcfw+9ffxl+ffttpGmpPLe8zPHQ3Ik2SY6WCs"

-- Z-Library's answer to logging in, with the user id and key that log in as the account from then on
function fixtures.zlibLogin(user_id, user_key)
    return require("dkjson").encode({
        success = 1,
        user = {
            id = user_id,
            email = "reader@example.com",
            name = "Reader",
            remix_userkey = user_key,
            downloads_today = 0,
            downloads_limit = 10,
        },
    })
end

-- what Z-Library answers with when something's wrong, e.g. "Please login"
function fixtures.zlibError(message)
    return require("dkjson").encode({
        success = 0,
        error = message,
    })
end

-- Z-Library's answer to a search, with the books, and the page after this one (or false on the last)
function fixtures.zlibResults(books, next_page, total)
    return require("dkjson").encode({
        success = 1,
        books = books,
        exactBooksCount = total or #books,
        pagination = {
            limit = 50,
            current = 1,
            before = false,
            next = next_page or false,
            total_items = total or #books,
            total_pages = 1,
        },
    })
end

-- a book as Z-Library describes it in its results (trimmed down to what the plugin reads, and a few more)
fixtures.ZLIB_1984 = {
    id = 15846732,
    content_type = "book",
    title = "Orwell, George - 1984 (Penguin)",
    author = "George Orwell [Orwell, George]",
    year = 2004,
    publisher = "Penguin UK",
    language = "English",
    cover = "https://covers.example/covers299/1984.jpg",
    filesize = 2158260,
    filesizeString = "2.06 MB",
    extension = "epub",
    md5 = "9d4f939243175e76e973a1555ed70ecc",
    hash = "728638",
    dl = "/dl/knMa5dywnD",
}

return fixtures
