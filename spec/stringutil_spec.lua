local helper = require("helper")

describe("StringUtil", function()
    local StringUtil

    before_each(function()
        helper.reset()
        StringUtil = require("util.stringutil")
    end)

    it("only accepts non-empty strings as valid", function()
        assert.is_true(StringUtil.assertValidString("a"))
        assert.is_false(StringUtil.assertValidString(""))
        assert.is_false(StringUtil.assertValidString(nil))
        assert.is_false(StringUtil.assertValidString(42))
    end)

    -- every helper returns an empty string for invalid input rather than erroring
    for _, name in ipairs({
        "trim",
        "collapseWhitespace",
        "collapseDots",
        "collapseDashes",
        "convertHtmlToText",
        "removeParentheses",
        "cleanTitle",
        "cleanFileName",
        "replaceCarriageReturns",
    }) do
        it(name .. " returns an empty string for invalid input", function()
            assert.are.equal("", StringUtil[name](nil))
            assert.are.equal("", StringUtil[name](""))
        end)
    end

    it("trims whitespace from both ends", function()
        assert.are.equal("dune", StringUtil.trim("  \tdune \n"))
    end)

    it("tells a title from its author at the last “by”", function()
        for text, expected in pairs({
            ["Dracula by Bram Stoker"] = { "Dracula", "Bram Stoker" },
            ["Stand by Me BY  Stephen King"] = { "Stand by Me", "Stephen King" },
            ["by Bram Stoker"] = { "", "Bram Stoker" },
            ["Dracula"] = {},
            ["Bygones Lullaby"] = {},
            ["Stand by "] = {},
        }) do
            local title, author = StringUtil.titleAndAuthor(text)
            assert.are.same(expected, { title and StringUtil.trim(title), author })
        end
    end)

    it("makes text plain to look for it however it's typed", function()
        for text, plain in pairs({
            ["Emily Brontë"] = "emily bronte",
            ["Les Misérables"] = "les miserables",
            -- as files from a Mac have it, with the accent as a character of its own
            ["Mise\u{301}rables"] = "miserables",
            ["Don’t Look “Now”"] = 'don\'t look "now"',
            ["Nguyễn, æsop & Weiß"] = "nguyen, aesop & weiss",
            ["ёлка"] = "елка",
            ["三体"] = "三体",
        }) do
            assert.are.equal(plain, StringUtil.plain(text))
        end
    end)

    it("collapses repeated whitespace, dots and dashes", function()
        assert.are.equal("a b c", StringUtil.collapseWhitespace("a  \t b\n\nc"))
        assert.are.equal("a.b.c", StringUtil.collapseDots("a...b..c"))
        assert.are.equal("a-b-c", StringUtil.collapseDashes("a---b--c"))
    end)

    it("converts html entities to text", function()
        assert.are.equal("Pride & Prejudice", StringUtil.convertHtmlToText("Pride &amp; Prejudice"))
    end)

    it("removes parenthesised and bracketed text", function()
        assert.are.equal("Dune", StringUtil.removeParentheses("Dune (Dune Chronicles 1) [Ace, 1990]"))
    end)

    describe("plural", function()
        local gettext

        before_each(function()
            gettext = require("gettext")
            -- a language without plurals, such as Japanese, for which KOReader always picks the first form
            gettext.ngettext = function(singular, plural)
                return gettext.translation[singular] and gettext.translation[singular][0] or singular, plural
            end
        end)

        it("goes by English's rule for what isn't translated", function()
            assert.are.equal("1 book", StringUtil.plural("1 book", "%1 books", 1))
            assert.are.equal("%1 books", StringUtil.plural("1 book", "%1 books", 7))
            assert.are.equal("%1 books", StringUtil.plural("1 book", "%1 books", 0))
        end)

        it("goes by the language's for what is", function()
            gettext.translation["1 book"] = { [0] = "%1冊" }
            assert.are.equal("%1冊", (StringUtil.plural("1 book", "%1 books", 7)))
        end)
    end)

    describe("cleanTitle", function()
        it("leaves a title as it's written, unlike a file name", function()
            assert.are.equal("Dune: Messiah / What if?", StringUtil.cleanTitle("Dune: Messiah / What if?"))
            assert.are.equal("Dune- Messiah - What if-", StringUtil.cleanFileName("Dune: Messiah / What if?"))
        end)

        it("leaves out what's in brackets, and the space around it", function()
            assert.are.equal("Dune", StringUtil.cleanTitle("  Dune (Dune Chronicles, Book 1) [1965] "))
            assert.are.equal("Dune - House Atreides", StringUtil.cleanTitle("Dune - House Atreides(Boom 2020)"))
        end)

        -- without which volume 2 was taken for volume 1, already downloaded
        it("keeps what tells books with the same title apart in brackets", function()
            for _, title in ipairs({
                "Les Misérables (Volume 2)",
                "Les Misérables [Tome II]",
                "Memorie delle Famiglie Nobili (Vol6)",
                "Der Herr der Ringe (2. Band)",
                "Calculus (3rd Edition)",
                "Physics (Std12 - English Medium)",
                "Adam Magazine (Volume 4, Number 4)",
                "The Count of Monte Cristo (The Wild and Wanton Edition Volume 1)",
                "Life and Character (Part One)",
                "Life and Character (Book 2)",
                "Life and Character (1 of 3)",
                "Battle Angel Alita (1–9)",
                "ノルウェイの森 (上)",
                "ノルウェイの森 (下巻)",
                "ノルウェイの森 (講談社文庫 下)",
                "三体 (下册)",
                "토지 (하)",
                "Война и мир (т. 2)",
                "Война и мир (том второй)",
                "Buddenbrooks (Zweiter Band)",
                "Les Misérables (Tome deuxième)",
                "Don Quijote (Segunda parte)",
                "I promessi sposi (Volume secondo)",
                "Emma (Volume the Second)",
                "ألف ليلة وليلة (الجزء 2)",
                "Suç ve Ceza (Cilt 2)",
            }) do
                assert.are.equal(title, StringUtil.cleanTitle(title .. " [Penguin, 1990]"))
                assert.are.equal(title, StringUtil.cleanFileName(title))
            end
        end)

        it("leaves out series, years and all else", function()
            for _, bracket in ipairs({
                "(Dune Chronicles 1)",
                "(Dune Chronicles #1)",
                "(1965)",
                "(1646-1668)",
                "(Part of the Dune Saga)",
                "(Boxed Set)",
                "(講談社文庫)",
                "(The Penguin Classics)",
                "[COMPLETE]",
                "()",
            }) do
                assert.are.equal("Dune", StringUtil.cleanTitle("Dune " .. bracket))
                assert.are.equal("Dune", StringUtil.cleanFileName("Dune " .. bracket))
            end
        end)

        it("keeps a title that is all in brackets", function()
            assert.are.equal("[Untitled]", StringUtil.cleanTitle(" [Untitled] "))
        end)

        it("leaves titles in other alphabets whole", function()
            local title =
                "Мастер и Маргарита: роман в двух частях, с иллюстрациями"
            assert.are.equal(title, StringUtil.cleanTitle(title))
        end)
    end)

    -- an address is written to curl's config file, where a line break or quote would add options of its own
    describe("isSafeUrl", function()
        it("accepts web addresses", function()
            assert.is_true(StringUtil.isSafeUrl("https://libgen.example/fictioncovers/2509000/abc_small.jpg"))
            assert.is_true(StringUtil.isSafeUrl("http://covers.example/a%20b.jpg?size=small&v=2#top"))
        end)

        it("refuses addresses with line breaks, spaces, quotes or backslashes in them", function()
            assert.is_false(StringUtil.isSafeUrl("https://covers.example/a.jpg\noutput = /mnt/us/koreader/reader.lua"))
            assert.is_false(StringUtil.isSafeUrl("https://covers.example/a.jpg\r"))
            assert.is_false(StringUtil.isSafeUrl("https://covers.example/a b.jpg"))
            assert.is_false(StringUtil.isSafeUrl('https://covers.example/a.jpg"'))
            assert.is_false(StringUtil.isSafeUrl("https://covers.example/a.jpg\\"))
        end)

        it("refuses anything that isn't a web address", function()
            assert.is_false(StringUtil.isSafeUrl("file:///etc/passwd"))
            assert.is_false(StringUtil.isSafeUrl("covers.example/a.jpg"))
            assert.is_false(StringUtil.isSafeUrl("https://"))
            assert.is_false(StringUtil.isSafeUrl(""))
            assert.is_false(StringUtil.isSafeUrl(nil))
        end)
    end)

    it("makes titles safe to use as file names", function()
        assert.are.equal("Dune- Messiah", StringUtil.cleanFileName("Dune: Messiah (Ace)"))
        -- which was left empty, naming the book's file only for its type, which hid it
        assert.are.equal("[Poems]", StringUtil.cleanFileName("[Poems]"))
        assert.are.equal("(Untitled) [2020]", StringUtil.cleanFileName(" (Untitled) [2020] "))
        -- unless there's nothing to name it after at all
        assert.are.equal("", StringUtil.cleanFileName("..."))
        assert.are.equal("AC-DC - The Story", StringUtil.cleanFileName("AC/DC -- The Story"))
        assert.are.equal("Title", StringUtil.cleanFileName("...Title... "))
        assert.are.equal("Mr. Mercedes", StringUtil.cleanFileName("Mr. Mercedes"))
    end)

    -- which a library's login is only ever sent to (see LibrarySites)
    describe("siteOf", function()
        it("gives an address's scheme, host and port, in small letters", function()
            assert.are.equal("http://192.168.1.10:8080", StringUtil.siteOf("http://192.168.1.10:8080/opds?x=1"))
            assert.are.equal("https://books.example:443", StringUtil.siteOf("HTTPS://Books.Example/calibre/opds"))
            assert.are.equal("http://nas.local:80", StringUtil.siteOf("http://nas.local"))
            assert.are.equal("http://[fd00::1]:8083", StringUtil.siteOf("http://[fd00::1]:8083/opds"))
        end)

        it("leaves out who an address logs into its site as", function()
            assert.are.equal("http://nas:8080", StringUtil.siteOf("http://will:secret@nas:8080/opds"))
        end)

        it("is nil for what isn't a web address", function()
            assert.is_nil(StringUtil.siteOf("ftp://nas/books"))
            assert.is_nil(StringUtil.siteOf("/opds"))
            assert.is_nil(StringUtil.siteOf("http://:8080/"))
            assert.is_nil(StringUtil.siteOf(nil))
        end)
    end)

    it("gives what's asked for at an address on its site", function()
        assert.are.equal("/opds/search/dune?offset=30", StringUtil.pathOf("http://nas:8080/opds/search/dune?offset=30"))
        assert.are.equal("/", StringUtil.pathOf("http://nas:8080"))
        assert.are.equal("/?q=1", StringUtil.pathOf("http://nas:8080?q=1#top"))
    end)

    -- which encrypted DNS can't look up, and a proxy on the internet can't reach
    describe("isLocalUrl", function()
        it("knows the addresses kept for a home network, and the device itself", function()
            for _, url in ipairs({
                "http://192.168.1.10:8080",
                "http://10.0.0.5/opds",
                "http://172.20.1.2",
                "http://127.0.0.1:8083",
                "http://169.254.3.4",
                "http://100.101.102.103",
                "http://[::1]:8080",
                "http://[fd12:3456::1]/",
                "http://[fe80::1]/",
            }) do
                assert.is_true(StringUtil.isLocalUrl(url), url)
            end
        end)

        it("knows the names a home network's DNS gives its devices", function()
            for _, url in ipairs({
                "http://nas:8080",
                "http://calibre.local",
                "https://books.lan/opds",
                "http://nas.home.arpa",
                "http://library.internal",
                "http://localhost:8083",
            }) do
                assert.is_true(StringUtil.isLocalUrl(url), url)
            end
        end)

        it("knows the rest are on the internet", function()
            for _, url in ipairs({
                "https://libgen.li",
                "https://books.example.com/calibre",
                "http://8.8.8.8",
                "http://172.32.0.1",
                "http://100.128.0.1",
                "https://[2001:db8::1]/",
                "not an address",
            }) do
                assert.is_false(StringUtil.isLocalUrl(url), url)
            end
        end)
    end)

    -- e.g. an OPDS catalogue's links, or where a site sends a request on to
    describe("absoluteUrl", function()
        local base = "http://nas:8080/opds/search/dune?offset=30"

        it("gives the address a link gives, as written on the page at an address", function()
            assert.are.equal("http://nas:8080/opds/search/x", StringUtil.absoluteUrl(base, "x"))
            assert.are.equal("http://nas:8080/opds/cover/1", StringUtil.absoluteUrl(base, "../cover/1"))
            assert.are.equal("http://nas:8080/get/epub/1", StringUtil.absoluteUrl(base, "/get/epub/1"))
            assert.are.equal("http://nas:8080/opds/search/dune?offset=60", StringUtil.absoluteUrl(base, "?offset=60"))
            assert.are.equal("http://covers.example/1.jpg", StringUtil.absoluteUrl(base, "//covers.example/1.jpg"))
            assert.are.equal("https://other.example/a", StringUtil.absoluteUrl(base, "https://other.example/a"))
            assert.are.equal("http://nas:8080/opds/x/", StringUtil.absoluteUrl(base, "./../x/"))
        end)

        it("is nil without a web address to go from", function()
            assert.is_nil(StringUtil.absoluteUrl("/opds", "x"))
            assert.is_nil(StringUtil.absoluteUrl(base, nil))
        end)
    end)

    describe("shorten", function()
        it("keeps what fits as it is", function()
            assert.are.equal("Dune", StringUtil.shorten("Dune", 4))
            assert.are.equal("Les Misérables", StringUtil.shorten("Les Misérables", 14))
            assert.are.equal("", StringUtil.shorten("", 4))
        end)

        it("ends what doesn't in an ellipsis, without cutting a letter in half or leaving a space before it", function()
            assert.are.equal("Dun…", StringUtil.shorten("Dune Messiah", 4))
            assert.are.equal("Dune…", StringUtil.shorten("Dune Messiah", 6))
            assert.are.equal("Les Mis…", StringUtil.shorten("Les Misérables", 8))
            assert.are.equal("Les Misé…", StringUtil.shorten("Les Misérables", 9))
        end)

        it("counts letters that are twice as wide as two", function()
            assert.are.equal("吾輩は猫", StringUtil.shorten("吾輩は猫", 8))
            assert.are.equal("吾輩は…", StringUtil.shorten("吾輩は猫である", 8))
        end)
    end)

    describe("shortenTitle", function()
        it("shortens a title as shorten does", function()
            assert.are.equal("Dune", StringUtil.shortenTitle("Dune", 4))
            assert.are.equal("Dune…", StringUtil.shortenTitle("Dune Messiah", 6))
            assert.are.equal("吾輩は…", StringUtil.shortenTitle("吾輩は猫である", 8))
            assert.are.equal("", StringUtil.shortenTitle("", 4))
        end)

        -- which made each volume of a set look the same
        it("keeps the number of the volume it ends in", function()
            for _, titles in ipairs({
                { "The Decline and Fall of the Roman Empire, Volume 3", "The Decline and Fall… Volume 3" },
                { "The Decline and Fall of the Roman Empire (Vol. 12)", "The Decline and Fall… (Vol. 12)" },
                { "The Decline and Fall of the Roman Empire – Part II", "The Decline and Fall o… Part II" },
                { "The Decline and Fall of the Roman Empire, 2nd Edition", "The Decline and Fa… 2nd Edition" },
                { "The Decline and Fall and Decline (Book 1 of 3)", "The Decline and… (Book 1 of 3)" },
                { "Der Untergang des Abendlandes und noch mehr, Band 2", "Der Untergang des Abend… Band 2" },
                {
                    "源氏物語源氏物語源氏物語源氏物語源氏物語 上",
                    "源氏物語源氏物語源氏物語源… 上",
                },
                {
                    "源氏物語源氏物語源氏物語源氏物語源氏物語下巻",
                    "源氏物語源氏物語源氏物語源…下巻",
                },
                {
                    "源氏物語源氏物語源氏物語源氏物語源氏物語第3巻",
                    "源氏物語源氏物語源氏物語…第3巻",
                },
            }) do
                assert.are.equal(titles[2], StringUtil.shortenTitle(titles[1], 31))
            end
        end)

        it("doesn't take other endings for one", function()
            for _, title in ipairs({
                "The Strange Case of Doctor Jekyll and of the",
                "The Strange Case of Doctor Jekyll and Mr Hyde",
                "Volume 3: The Strange Case of Doctor Jekyll",
            }) do
                assert.are.equal(StringUtil.shorten(title, 30), StringUtil.shortenTitle(title, 30))
            end
        end)

        it("cuts it off where there's hardly room for more", function()
            assert.are.equal("Dune, Vo…", StringUtil.shortenTitle("Dune, Volume 3 of the third edition 12", 9))
            assert.are.equal("Dune,…", StringUtil.shortenTitle("Dune, Volume 3", 7))
        end)
    end)

    describe("lower", function()
        it("puts text in small letters", function()
            assert.are.equal("dune messiah", StringUtil.lower("Dune MESSIAH"))
        end)

        -- which has no util.stringLower, and so closed on looking through the books found
        it("does before KOReader v2026.03 too, with text that isn't all UTF-8", function()
            local util = require("util")
            util.stringLower = nil
            util.fixUtf8 = function(text, replacement)
                return (text:gsub("\255", replacement))
            end
            helper.stub("ffi/utf8proc", {
                lowercase = function(text)
                    assert(not text:find("\255"), "KOReader would exit on it")
                    return (text:lower():gsub("É", "é"))
                end,
            })
            assert.are.equal("les misérables ?", StringUtil.lower("LES MISÉRABLES \255"))
        end)
    end)

    it("turns the line breaks in github's release notes into new lines", function()
        assert.are.equal("line 1\nline 2\n", StringUtil.replaceCarriageReturns("line 1\r\nline 2\r\n"))
    end)
end)
