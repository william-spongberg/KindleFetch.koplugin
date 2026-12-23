local StringUtil = require("util.stringutil")

-- reads an OPDS catalogue's Atom feed, e.g. Calibre's or Calibre-Web's, however it's written (prefixes, quotes, CDATA)
local OpdsFeed = {}

-- the attributes of a tag, by their names (in small letters, without their prefixes), as text
local function attributes(tag)
    local found = {}
    for name, __, value in tag:gmatch("([%w_.:-]+)%s*=%s*([\"'])(.-)%2") do
        found[(name:gsub("^.*:", "")):lower()] = StringUtil.convertHtmlToText(value)
    end
    return found
end

-- the pattern that finds an element named name (and not one whose name only starts with it): its tag, and what's in it
local function elementPattern(name)
    return "(<" .. name .. "%f[%s>][^>]*>)(.-)</" .. name .. ">"
end

-- what's between the tags of the first of the elements named name in xml, or nil where there's none
local function element(xml, name)
    return (select(2, xml:match(elementPattern(name))))
end

-- what an element says, as it's shown, or nil, from its tag and what's in it, without any tags there, or escaped ones
-- where its tag says it's HTML (otherwise those are only text, e.g. <3)
local function shownText(tag, value)
    value = StringUtil.convertHtmlToText((value:gsub("<[^>]*>", "")))
    if (attributes(tag).type or ""):lower() == "html" then
        value = value:gsub("<[^>]*>", "")
    end
    value = StringUtil.trim(StringUtil.collapseWhitespace(value))
    return value ~= "" and value or nil
end

-- what the first of the elements named name in xml says (see shownText), or nil where there's none
local function text(xml, name)
    local tag, value = xml:match(elementPattern(name))
    return tag and shownText(tag, value)
end

-- the links in xml, each its rel, href, type and title, and how many bytes what it links to is (its length)
local function links(xml)
    local found = {}
    for tag in xml:gmatch("<link%s[^>]*>") do
        local attrs = attributes(tag)
        if attrs.href then
            table.insert(found, {
                rel = attrs.rel,
                href = StringUtil.trim(attrs.href),
                type = attrs.type and attrs.type:lower(),
                title = attrs.title,
                length = tonumber(attrs.length),
            })
        end
    end
    return found
end

-- the encodings some feeds are in rather than UTF-8, which are read alike: Windows', or as good as, where it has more
local WINDOWS_ENCODINGS = { ["iso-8859-1"] = true, ["latin1"] = true, ["windows-1252"] = true, ["cp1252"] = true }
-- the characters it has from 128 on, in order ("?" where it has none), before those from 160 on, which Unicode has too
local WINDOWS_CHARACTERS = {}
for character in
    ("€?‚ƒ„…†‡ˆ‰Š‹Œ?Ž??‘’“”•–—˜™š›œ?žŸ"):gmatch(
        "[%z\1-\127\194-\244][\128-\191]*"
    )
do
    table.insert(WINDOWS_CHARACTERS, character)
end

-- the feed in body in UTF-8, where it says it's in one of those
local function toUtf8(body)
    local encoding = body:match("^%s*<%?xml[^>]*%sencoding%s*=%s*[\"']([^\"']+)")
    if not (encoding and WINDOWS_ENCODINGS[encoding:lower()]) then
        return body
    end
    return (
        body:gsub("[\128-\255]", function(character)
            local byte = character:byte()
            if byte < 160 then
                return WINDOWS_CHARACTERS[byte - 127]
            end
            return byte < 192 and "\194" .. character or "\195" .. string.char(byte - 64)
        end)
    )
end

-- the feed in body, or nil if not one; an entry's published is when Calibre added it, but Calibre-Web's when published
function OpdsFeed.parse(body)
    if type(body) ~= "string" then
        return nil
    end
    body = toUtf8(body)
    -- without comments, CDATA (its text escaped instead) or prefixes before names (as in atom:entry or dc:language)
    body = body:gsub("<!%-%-.-%-%->", "")
    body = body:gsub("<!%[CDATA%[(.-)%]%]>", function(cdata)
        return (cdata:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
    end)
    body = body:gsub("<(/?)[%w_.-]+:([%w_.-]+)", "<%1%2")
    if not body:find("<feed[%s>]") then
        return nil
    end

    local feed = { entries = {} }
    -- the feed's own, without its entries'
    local head = body:gsub("<entry%f[%s>].-</entry>", "")
    feed.title = text(head, "title")
    feed.author_uri = text(element(head, "author") or "", "uri")
    feed.links = links(head)

    for entry_xml in body:gmatch("<entry%f[%s>].-</entry>") do
        local entry = {
            id = text(entry_xml, "id"),
            title = text(entry_xml, "title"),
            authors = {},
            languages = {},
            issued = text(entry_xml, "issued") or text(entry_xml, "date"),
            published = text(entry_xml, "published"),
            links = links(entry_xml),
        }
        for __, author_xml in entry_xml:gmatch(elementPattern("author")) do
            table.insert(entry.authors, text(author_xml, "name"))
        end
        for tag, language in entry_xml:gmatch(elementPattern("language")) do
            table.insert(entry.languages, shownText(tag, language))
        end
        table.insert(feed.entries, entry)
    end
    return feed
end

-- the search template for Atom results that an OpenSearch description in body gives, or nil where it has none
function OpdsFeed.searchTemplate(body)
    if type(body) ~= "string" then
        return nil
    end
    body = body:gsub("<(/?)[%w_.-]+:([%w_.-]+)", "<%1%2")
    for tag in body:gmatch("<Url%s[^>]*>") do
        local attrs = attributes(tag)
        if attrs.template and attrs.type and attrs.type:lower():find("application/atom+xml", 1, true) then
            return StringUtil.trim(attrs.template)
        end
    end
end

return OpdsFeed
