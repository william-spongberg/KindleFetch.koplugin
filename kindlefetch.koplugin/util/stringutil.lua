local util = require("util")
local _ = require("gettext")

local StringUtil = {}

function StringUtil.assertValidString(text)
    if type(text) ~= "string" or text == "" then
        return false
    end
    return true
end

-- those of the given parts that are text (rather than nil or empty), joined with " · ", as a book's details are shown
function StringUtil.joinDetails(...)
    local parts = {}
    for i = 1, select("#", ...) do
        local part = select(i, ...)
        if StringUtil.assertValidString(part) then
            table.insert(parts, part)
        end
    end
    return table.concat(parts, " · ")
end

-- the singular or plural of a message, for the number. KOReader goes by the rule of the user's language even for one
-- that isn't translated to it, so in English, e.g. "1 book" for any number of them in Japanese
function StringUtil.plural(singular, plural, n)
    if _.translation[singular] then
        return _.ngettext(singular, plural, n)
    end
    return n == 1 and _(singular) or _(plural)
end

function StringUtil.trim(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end
    -- remove spaces at start and end
    return text:gsub("^%s+", ""):gsub("%s+$", "")
end

-- the title (empty in "by Bram Stoker") and author in e.g. "Dracula by Bram Stoker", at the last "by", or nil
function StringUtil.titleAndAuthor(text)
    return (" " .. text):match("^(.*)%s[Bb][Yy]%s+(%S.*)$")
end

function StringUtil.collapseWhitespace(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end
    return text:gsub("%s+", " ")
end

function StringUtil.collapseDots(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end
    return text:gsub("%.+", ".")
end

function StringUtil.collapseDashes(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end
    return text:gsub("-+", "-")
end

-- text, cut short with an ellipsis where it's wider than max_width letters, with e.g. Chinese ones counting as two
function StringUtil.shorten(text, max_width)
    local width, fits = 0, 0
    for position, char in text:gmatch("()([%z\1-\127\194-\244][\128-\191]*)") do
        width = width + (char:byte() >= 0xE3 and 2 or 1)
        if width > max_width then
            return (text:sub(1, fits):gsub("%s+$", "")) .. "…"
        elseif width < max_width then
            -- (leaving room for the ellipsis)
            fits = position + #char - 1
        end
    end
    return text
end

-- text in small letters, whatever its alphabet, as KOReader's util.stringLower has it, which came in v2026.03
function StringUtil.lower(text)
    if util.stringLower then
        return util.stringLower(text)
    end
    return require("ffi/utf8proc").lowercase(util.fixUtf8(text, "?"))
end

-- the letters without their accents, by those with them, and quotes and apostrophes as they're typed
local PLAIN = {}
for plain, accented in pairs({
    a = "àáâãäåāăąǎạảấầẩẫậắằẳẵặ",
    c = "çćĉċč",
    d = "ďđ",
    e = "èéêëēĕėęěẹẻẽếềểễệ",
    g = "ĝğġģ",
    h = "ĥħ",
    i = "ìíîïĩīĭįıỉị",
    j = "ĵ",
    k = "ķ",
    l = "ĺļľŀł",
    n = "ñńņň",
    o = "òóôõöøōŏőǒọỏốồổỗộơớờởỡợ",
    r = "ŕŗř",
    s = "śŝşšș",
    t = "ţťŧț",
    u = "ùúûüũūŭůűųǔụủưứừửữự",
    w = "ŵ",
    y = "ýÿŷỳỵỷỹ",
    z = "źżž",
    ae = "æ",
    oe = "œ",
    ss = "ß",
    ["е"] = "ё",
    ["α"] = "ά",
    ["ε"] = "έ",
    ["η"] = "ή",
    ["ι"] = "ίϊΐ",
    ["ο"] = "ό",
    ["υ"] = "ύϋΰ",
    ["ω"] = "ώ",
    ["'"] = "‘’ʼ",
    ['"'] = "“”„",
}) do
    for char in accented:gmatch("[\194-\244][\128-\191]+") do
        PLAIN[char] = plain
    end
end

-- text to look for, or in, however it's typed: in small letters, without accents (also those that are characters of
-- their own, as files from a Mac have them)
function StringUtil.plain(text)
    return (
        StringUtil.lower(text)
            :gsub("\204[\128-\191]", "")
            :gsub("\205[\128-\175]", "")
            :gsub("[\194-\244][\128-\191]+", PLAIN)
    )
end

function StringUtil.convertHtmlToText(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end
    return util.htmlEntitiesToUtf8(text)
end

function StringUtil.removeParentheses(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end
    -- remove anything in brackets, (...) or [...]
    text = text:gsub("%s*%([^)]*%)", "") -- remove (...)
    text = text:gsub("%s*%[[^%]]*%]", "") -- remove [...]
    return text
end

-- each word in a list of them, for looking them up
local function wordSet(list)
    local set = {}
    for word in list:gmatch("%S+") do
        set[word] = true
    end
    return set
end

-- what's numbered in books with the same title: volumes, editions and school years, as they're called in small letters
local VOLUME_WORDS = wordSet(
    "vol vols volume volumes v part parts pt band bd teil tome t partie tomo parte tom deel bind том часть 巻 卷 册 권 "
        .. "edition editions ed édition edición auflage aufl ausgabe std class grade level т ч "
        .. "volumen volym del osa część díl kötet cilt τόμος μέρος jilid tập quyển เล่ม "
        .. "الجزء جزء المجلد مجلد جلد כרך חלק"
)
-- and what else can be beside a number that's all there is in brackets, as in "(Book 1 of 3)"
local COUNT_WORDS = wordSet("book books bk buch livre libro книга no nr number issue of and to the")
-- numbers as words, and what follows ones like 2nd
local NUMBER_WORDS = wordSet(
    "one two three four five six seven eight nine ten first second third fourth fifth sixth seventh eighth ninth tenth "
        .. "i ii iii iv v vi vii viii ix x xi xii xiii xiv xv xvi xvii xviii xix xx "
        .. "premier première deuxième second seconde troisième erster zweiter dritter erstes zweites drittes "
        .. "primero primera segundo segunda tercero tercera primo prima secondo seconda terzo terza "
        .. "первый первая второй вторая третий третья"
)
-- the first, middle and last parts of a book in Chinese, Japanese and Korean, alone or with a word for part (e.g. 上巻)
local EASTERN_PARTS = {}
for which in ("上 中 下 前 後 后 상 중 하"):gmatch("%S+") do
    EASTERN_PARTS[which] = true
    for part in ("巻 卷 編 编 篇 册 冊 集 部 권 편"):gmatch("%S+") do
        EASTERN_PARTS[which .. part] = true
    end
end
local ORDINAL_ENDINGS = wordSet("st nd rd th er re e ème")

-- whether what's in brackets tells books with the same title apart, e.g. "(Volume 2)", "(2nd Edition)" or "(1 of 3)",
-- rather than being a year, or a series, even with its number, e.g. "(Dune Chronicles, Book 1)"
local function tellsApart(bracket)
    local words = {}
    -- (with a number apart from the letters beside it, as in "Vol2", and dashes like – left out)
    local text = StringUtil.lower(bracket):gsub("\226\128[\144-\175]", " "):gsub("%d+", " %0 ")
    for word in text:gmatch("[%w\128-\255]+") do
        if not (ORDINAL_ENDINGS[word] and (words[#words] or ""):find("^%d+$")) then
            table.insert(words, word)
        end
    end
    local numbered, named = false, false
    for i, word in ipairs(words) do
        if EASTERN_PARTS[word] then
            return true
        end
        local beside_volume = VOLUME_WORDS[words[i - 1]] or VOLUME_WORDS[words[i + 1]]
        if NUMBER_WORDS[word] or word:find("^%d%d?%d?$") or word:find("^%d+$") and VOLUME_WORDS[words[i - 1]] then
            if beside_volume then
                return true
            end
            numbered = true
        elseif not (VOLUME_WORDS[word] or COUNT_WORDS[word]) then
            named = true
        end
    end
    return numbered and not named
end

-- the letters text starts with, each whole, as a list
local function charsOf(text)
    local chars = {}
    for char in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        table.insert(chars, char)
    end
    return chars
end

-- a word's parts in small letters, without what's around them, and a number apart from letters beside it, as in "Vol.2"
local function partsOf(word)
    -- (dashes like –, then Chinese's own brackets)
    local text = StringUtil.lower(word):gsub("\226\128[\144-\175]", " "):gsub("\239\188[\136\137]", " ")
    return text:gsub("%d+", " %0 "):gmatch("[%w\128-\255]+")
end

-- what a title ends in that tells it from others that start the same, e.g. "Volume 3", "(Book 1 of 3)" or "下巻"
local LINKING_WORDS = wordSet("of and to the 第")
local function numberedEnding(title)
    -- (in Chinese and Japanese it can come straight after the rest)
    local last_two = title:match("[\227-\233][\128-\191][\128-\191][\227-\233][\128-\191][\128-\191]$") or ""
    local number, part = title:match("(%d+)([\227-\237][\128-\191][\128-\191])$")
    if EASTERN_PARTS[last_two] or EASTERN_PARTS[last_two:sub(-3)] then
        return EASTERN_PARTS[last_two] and last_two or last_two:sub(-3)
    elseif VOLUME_WORDS[part] then
        return title:match("第%d+[\128-\255]+$") or number .. part
    end

    local starts = {}
    for start in title:gmatch("()%S+") do
        table.insert(starts, start)
    end
    local ending, has_number = nil, false
    for i = #starts, 2, -1 do
        local is_linking = true
        for word in partsOf(title:sub(starts[i], (starts[i + 1] or 0) - 1)) do
            local is_number = word:find("^%d%d?%d?$") or NUMBER_WORDS[word] or EASTERN_PARTS[word]
            if not (is_number or VOLUME_WORDS[word] or COUNT_WORDS[word] or ORDINAL_ENDINGS[word]) then
                return ending
            end
            has_number = has_number or is_number and true
            is_linking = is_linking and LINKING_WORDS[word]
        end
        if has_number and not is_linking then
            ending = title:sub(starts[i])
        end
    end
    return ending
end

-- as much of a title as fits(text) says there's room for, cut short with an ellipsis, but keeping a number it ends in,
-- which tells a set's volumes apart; left whole without one where only_numbered, for what cuts it short itself
function StringUtil.cutTitle(title, fits, only_numbered)
    local ending = numberedEnding(title)
    if only_numbered and not ending or fits(title) then
        return title
    end
    if ending then
        local before = title:sub(1, #title - #ending)
        ending = before:find("%s$") and " " .. ending or ending
        if not fits("……" .. ending) then
            ending = nil
        end
    end
    local chars = charsOf(ending and title:sub(1, #title - #ending) or title)
    local function cutTo(count)
        return (table.concat(chars, "", 1, count):gsub("%s+$", "")) .. "…" .. (ending or "")
    end
    local fitting, too_long = 0, #chars
    while too_long - fitting > 1 do
        local count = math.floor((fitting + too_long) / 2)
        if fits(cutTo(count)) then
            fitting = count
        else
            too_long = count
        end
    end
    return cutTo(fitting)
end

-- a title cut short (see cutTitle) where it's wider than max_width letters (see shorten)
function StringUtil.shortenTitle(title, max_width)
    return StringUtil.cutTitle(title, function(text)
        return StringUtil.shorten(text, max_width) == text
    end)
end

-- a title without what's in brackets, which Library Genesis adds its series in, but for what tells volumes apart
local function withoutBrackets(title)
    local function kept(space, bracket)
        return tellsApart(bracket) and space .. bracket or ""
    end
    return (title:gsub("(%s*)(%([^)]*%))", kept):gsub("(%s*)(%[[^%]]*%])", kept))
end

-- a title as it's written, for showing on screen, without what Library Genesis adds in brackets (such as its series)
function StringUtil.cleanTitle(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end

    local title = StringUtil.trim(StringUtil.collapseWhitespace(withoutBrackets(text)))
    -- unless that's all there is of it
    if title == "" then
        title = StringUtil.trim(StringUtil.collapseWhitespace(text))
    end
    return title
end

-- whether text is a safe web address: mirrors are on a page anyone edits, and a quote or line break adds curl options
function StringUtil.isSafeUrl(text)
    return type(text) == "string" and text:find('^https?://[^%c%s"\\]+$') ~= nil
end

-- a web address's scheme, host (in small letters), port (even if not given) and path and query, without a login, or nil
local function urlParts(url)
    if type(url) ~= "string" then
        return nil
    end
    local scheme, authority, rest = url:match("^(%a[%w+.-]*)://([^/?#]*)([^#]*)")
    scheme = scheme and scheme:lower()
    if scheme ~= "http" and scheme ~= "https" then
        return nil
    end
    authority = authority:gsub("^.*@", "")
    local host, port = authority:match("^(%[[^%]]*%])(.*)$")
    if not host then
        host, port = authority:match("^([^:]*)(.*)$")
    end
    port = port:match("^:(%d*)$") or (port == "" and "")
    if host == "" or not port then
        return nil
    end
    if port == "" then
        port = scheme == "https" and "443" or "80"
    end
    return scheme, (host:lower():gsub("%.$", "")), port, rest
end

-- the site a web address is on as its scheme, host and port (even if not given), shared by those on one site, or nil
function StringUtil.siteOf(url)
    local scheme, host, port = urlParts(url)
    return scheme and string.format("%s://%s:%s", scheme, host, port) or nil
end

-- what's asked for at a web address on its site, its path and query, e.g. "/opds/search/dune?offset=30"
function StringUtil.pathOf(url)
    local scheme, _, _, rest = urlParts(url)
    if not scheme then
        return nil
    end
    return rest:find("^/") and rest or "/" .. rest
end

-- the names a network's own DNS gives its devices, which the internet's can't look up
local LOCAL_DOMAINS = { "local", "lan", "home", "home.arpa", "internal", "intranet", "localdomain", "localhost" }

-- whether a web address is local (private ranges, Tailscale's, local names), which encrypted DNS or proxies can't reach
function StringUtil.isLocalUrl(url)
    local scheme, host = urlParts(url)
    if not scheme then
        return false
    end
    local a, b = host:match("^(%d+)%.(%d+)%.%d+%.%d+$")
    if a then
        a, b = tonumber(a), tonumber(b)
        return a == 10
            or a == 127
            or (a == 172 and b >= 16 and b <= 31)
            or (a == 192 and b == 168)
            or (a == 169 and b == 254)
            or (a == 100 and b >= 64 and b <= 127)
    end
    local ipv6 = host:match("^%[(.*)%]$")
    if ipv6 then
        return ipv6 == "::1" or ipv6:find("^f[cd]") ~= nil or ipv6:find("^fe[89ab]") ~= nil
    end
    if not host:find(".", 1, true) then
        return true
    end
    for __, domain in ipairs(LOCAL_DOMAINS) do
        if host == domain or host:sub(-#domain - 1) == "." .. domain then
            return true
        end
    end
    return false
end

-- the path without its . and .. parts, as a browser asks for it
local function withoutDots(path)
    local parts = {}
    for part in path:gmatch("[^/]+") do
        if part == ".." then
            table.remove(parts)
        elseif part ~= "." then
            table.insert(parts, part)
        end
    end
    local ends_folder = path:find("/$") or path:find("/%.%.?$")
    local result = "/" .. table.concat(parts, "/")
    return (ends_folder and #parts > 0) and result .. "/" or result
end

-- the full web address of a link href on the page at base, which can leave out what it shares, or nil if base isn't one
function StringUtil.absoluteUrl(base, href)
    if type(href) ~= "string" then
        return nil
    end
    href = StringUtil.trim(href)
    if href:find("^%a[%w+.-]*:") then
        return href
    end
    local scheme, authority, path, query = (base or ""):match("^(%a[%w+.-]*)://([^/?#]*)([^?#]*)(%??[^#]*)")
    if not scheme then
        return nil
    end
    if href:find("^//") then
        return scheme .. ":" .. href
    end
    local site = scheme .. "://" .. authority
    path = path ~= "" and path or "/"
    if href == "" or href:find("^#") then
        return site .. path .. query .. href
    end
    if href:find("^%?") then
        return site .. path .. href
    end
    local href_path, href_rest = href:match("^([^?#]*)(.*)$")
    if not href_path:find("^/") then
        href_path = path:gsub("[^/]*$", "") .. href_path
    end
    return site .. withoutDots(href_path) .. href_rest
end

local function safeFileName(text)
    text = text:gsub('[<>:"/\\|?*]', "-") -- replace invalid chars with dash
    text = text:gsub("^[%s%.]+", "") -- remove leading spaces/dots
    text = text:gsub("[%s%.]+$", "") -- remove trailing spaces/dots
    return StringUtil.collapseWhitespace(StringUtil.collapseDashes(StringUtil.collapseDots(text)))
end

-- a title as a file is named, without Library Genesis' brackets unless that's all, as "[Poems]" made a hidden ".epub"
function StringUtil.cleanFileName(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end

    local name = safeFileName(withoutBrackets(text))
    if name == "" then
        name = safeFileName(text)
    end
    return name
end

function StringUtil.replaceCarriageReturns(text)
    if not StringUtil.assertValidString(text) then
        return ""
    end

    return text:gsub("\r\n", "\n")
end

return StringUtil
