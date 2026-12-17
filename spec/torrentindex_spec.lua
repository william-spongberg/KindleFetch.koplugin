describe("TorrentIndex", function()
    local helper = require("helper")
    local dir
    local Bencode, TorrentFiles, TorrentIndex, TorrentMeta

    -- AACIDs as Anna's Archive's zlib3 collection has them: a book's file, and the record of it
    local FILE_AACID = "aacid__zlib3_files__20230808T051503Z__22433983__NRgUGwTJYJpkQjTbz2jA3M"
    local RECORD_AACID = "aacid__zlib3_records__20230808T014342Z__22433983__URsJNGy5CjokTsNT6hUmmj"
    local OTHER_AACID = "aacid__ia2_acsmpdf_files__20231008T203648Z__ia_1234__22ALZqNy6nxgG2rmhTb8cc"
    local MD5 = "0123456789abcdef0123456789abcdef"

    -- a torrent of files named as Anna's Archive and Library Genesis name them, with made-up pieces: its info hash
    local function addTorrent()
        local files = {}
        for __, name in ipairs({ FILE_AACID, OTHER_AACID, MD5 .. ".cbz", "README.txt" }) do
            table.insert(files, { length = 1000, path = { name } })
        end
        local data = Bencode.encode({
            info = {
                name = "annas_archive_data__aacid__zlib3_files",
                ["piece length"] = 16384,
                pieces = string.rep("\0", 20),
                files = files,
            },
        })
        local torrent = assert(TorrentMeta.parse(data))
        assert(TorrentFiles.save(torrent.info_hash, data))
        return torrent.info_hash
    end

    -- a metadata file of lines at name in the tmpdir, compressed with zstd where it ends in .zst: its path
    local function metadataFile(name, lines)
        local path = dir .. "/" .. name
        local text = table.concat(lines, "\n") .. "\n"
        if name:find("%.zst$") then
            local plain = path:gsub("%.zst$", "")
            helper.writeFile(plain, text)
            helper.run(string.format("zstd -q -f %q -o %q", plain, path))
        else
            helper.writeFile(path, text)
        end
        return path
    end

    before_each(function()
        helper.reset()
        dir = helper.tmpdir("metadata")
        helper.state.data_dir = helper.tmpdir("data")
        helper.run("mkdir -p " .. helper.quote(helper.state.data_dir .. "/settings"))
        Bencode = require("util.bencode")
        TorrentFiles = require("util.torrentfiles")
        TorrentIndex = require("util.torrentindex")
        TorrentMeta = require("util.torrentmeta")
    end)

    it("reads what an AACID says", function()
        assert.are.same({ "zlib3", "22433983" }, { TorrentIndex.parseAacid(FILE_AACID) })
        assert.are.same({ "zlib3", "22433983" }, { TorrentIndex.parseAacid(RECORD_AACID) })
        assert.are.same({ "ia2_acsmpdf", "ia_1234" }, { TorrentIndex.parseAacid(OTHER_AACID) })
        assert.are.same({ "duxiu", nil }, {
            TorrentIndex.parseAacid("aacid__duxiu_records__20240130T000000Z__6Gn8ccRY2HY5SWh3ZtpEPo"),
        })
        assert.is_nil(TorrentIndex.parseAacid("Dune.epub"))
    end)

    it("reads a record's title, author and file type, as each collection names them", function()
        assert.are.same(
            {
                title = "Dune",
                author = "Frank Herbert",
                extension = "epub",
                year = "1965",
                language = "en",
                md5 = MD5,
            },
            TorrentIndex.fieldsOf({
                aacid = RECORD_AACID,
                metadata = {
                    title = "Dune",
                    author = "Frank Herbert",
                    extension = ".EPUB",
                    year = 1965,
                    language = "en",
                    md5_reported = MD5:upper(),
                },
            })
        )
        -- as the metadata of Anna's Archive's search index has them
        assert.are.same(
            { title = "Emma", author = "Jane Austen", extension = "pdf", language = "en, fr" },
            TorrentIndex.fieldsOf({
                _source = {
                    file_unified_data = {
                        title_best = "Emma",
                        author_best = "Jane Austen",
                        extension_best = "pdf",
                        language_codes = { "en", "fr" },
                    },
                },
            })
        )
        -- and a list of JSON of another's
        assert.are.same(
            { title = "Lolly", extension = "cbz", md5 = MD5 },
            TorrentIndex.fieldsOf({
                md5 = MD5,
                title = "Lolly",
                format = "cbz",
                author = "  ",
            })
        )
    end)

    for __, name in ipairs({ "zlib3_records.jsonl", "zlib3_records.jsonl.zst" }) do
        it("matches the torrent's files to their records in " .. name .. ", by AACID, primary id and md5", function()
            local info_hash = addTorrent()
            local path = metadataFile(name, {
                -- the record of the zlib3 file, which it's matched to by their primary id
                string.format(
                    '{"aacid":"%s","metadata":{"zlibrary_id":22433983,"title":"Dune","author":"Frank Herbert",'
                        .. '"extension":"epub","year":"1965","language":"english","md5_reported":"%s"}}',
                    RECORD_AACID,
                    string.rep("a", 32)
                ),
                -- the ia2 file, by its own AACID, which says less
                string.format('{"aacid":"%s","metadata":{"title":"Notes"}}', OTHER_AACID),
                -- Library Genesis' comic, by its md5
                string.format('{"md5":"%s","title":"Lolly","author":"Ann","extension":"cbz"}', MD5:upper()),
                -- and many of other books
                string.format('{"aacid":"%s","metadata":{"title":"Other"}}', RECORD_AACID:gsub("22433983", "9")),
                "",
                "not JSON",
            })
            assert.are.same({ 3, 4 }, { TorrentIndex.import(info_hash, path) })

            TorrentIndex.forget(info_hash)
            local index = TorrentIndex.load(info_hash)
            assert.are.same({
                title = "Dune",
                author = "Frank Herbert",
                extension = "epub",
                year = "1965",
                language = "english",
                md5 = string.rep("a", 32),
            }, index[1])
            assert.are.same({ title = "Notes" }, index[2])
            assert.are.same({ title = "Lolly", author = "Ann", extension = "cbz", md5 = MD5 }, index[3])
            assert.is_nil(index[4])
        end)
    end

    it("adds to what was imported before, keeping what was known", function()
        local info_hash = addTorrent()
        TorrentIndex.import(
            info_hash,
            metadataFile("a.jsonl", {
                string.format('{"aacid":"%s","metadata":{"title":"Notes"}}', OTHER_AACID),
            })
        )
        assert.are.same({ 2, 4 }, {
            TorrentIndex.import(
                info_hash,
                metadataFile("b.jsonl", {
                    string.format('{"aacid":"%s","metadata":{"title":"Notes 2","extension":"pdf"}}', OTHER_AACID),
                    string.format('{"md5":"%s","title":"Lolly"}', MD5),
                })
            ),
        })
        assert.are.same({ title = "Notes", extension = "pdf" }, TorrentIndex.load(info_hash)[2])
    end)

    it("says why a file can't be imported", function()
        local info_hash = addTorrent()
        local none, err = TorrentIndex.import(info_hash, dir .. "/missing.jsonl")
        assert.is_nil(none)
        assert.are.equal("the file couldn't be read", err)

        local damaged = dir .. "/damaged.jsonl.zst"
        helper.writeFile(damaged, "\40\181\47\253" .. string.rep("\255", 64))
        none, err = TorrentIndex.import(info_hash, damaged)
        assert.is_nil(none)
        assert.are.equal("the file is damaged, or isn't one of metadata", err)

        none, err = TorrentIndex.import(string.rep("0", 40), metadataFile("c.jsonl", { "{}" }))
        assert.is_nil(none)
        assert.matches("torrent is missing", err)
    end)

    it("matches a file by the md5 an import before found, as a collection's records name its books by md5", function()
        local info_hash = addTorrent()
        TorrentIndex.import(
            info_hash,
            metadataFile("a.jsonl", {
                string.format('{"aacid":"%s","metadata":{"md5_reported":"%s"}}', OTHER_AACID, string.rep("b", 32)),
            })
        )
        assert.are.same({ 1, 4 }, {
            TorrentIndex.import(
                info_hash,
                metadataFile("b.jsonl", {
                    string.format('{"id":"md5:%s","title":"Found by md5"}', string.rep("b", 32)),
                })
            ),
        })
        assert.are.same({ md5 = string.rep("b", 32), title = "Found by md5" }, TorrentIndex.load(info_hash)[2])
    end)

    it("is forgotten with its torrent", function()
        local info_hash = addTorrent()
        TorrentIndex.import(info_hash, metadataFile("a.jsonl", { string.format('{"md5":"%s","title":"L"}', MD5) }))
        assert.are.equal("L", TorrentIndex.load(info_hash)[3].title)
        TorrentFiles.remove(info_hash)
        -- (as once its library's removed, and the torrent added again)
        addTorrent()
        assert.are.same({}, TorrentIndex.load(info_hash))
    end)
end)
