local lfs = require("libs/libkoreader-lfs")
local Bencode = require("util.bencode")
local TorrentFiles = require("util.torrentfiles")
local ZstdLines = require("util.zstdlines")
local LogUtil = require("util.logutil")
local _ = require("gettext")

-- the titles, authors and file types of a torrent's books, read from a metadata file beside it, as a torrent of Anna's
-- Archive's names its files by their AACIDs (see Anna's Archive Containers), or Library Genesis' by their md5s; a
-- file of JSON lines, compressed with zstd or not, each a record matched to the torrent's files by its AACID, the
-- AACID's primary id (which joins a collection's files to its records), or an md5
local TorrentIndex = {}

-- each torrent's index once read, by info hash, with whether it was saved: { entries, saved }
local loaded = {}

-- what an AACID says: its collection, without _files or _records, and its primary id where it has one, e.g.
-- aacid__zlib3_files__20230808T051503Z__22433983__NRgUGwTJYJpkQjTbz2jA3M is of zlib3, 22433983
function TorrentIndex.parseAacid(aacid)
    local collection, rest = tostring(aacid):match("^aacid__(.-)__%d%d%d%d%d%d%d%dT%d%d%d%d%d%dZ__(.+)$")
    if not collection then
        return nil
    end
    local base = collection:gsub("_records$", ""):gsub("_files$", "")
    return base, rest:match("^(.+)__[%w]+$")
end

-- the keys the file can be matched by (see import)
local function keysOf(file)
    local name = file.path[#file.path]
    local stem = name:gsub("%.[%w]+$", "")
    local keys = {}
    local base, primary_id = TorrentIndex.parseAacid(stem)
    if base then
        table.insert(keys, "aacid:" .. stem)
        if primary_id then
            table.insert(keys, "id:" .. base .. "/" .. primary_id)
        end
    end
    if #stem == 32 and stem:match("^%x+$") then
        table.insert(keys, "md5:" .. stem:lower())
    end
    return keys
end

-- the first of the fields a record has as text, from the parts of it they may be in, a list's items joined
local function firstText(parts, names)
    for __, part in ipairs(parts) do
        for __, name in ipairs(names) do
            local value = part[name]
            if type(value) == "number" then
                return tostring(value)
            elseif type(value) == "string" and value:find("%S") then
                return value
            elseif type(value) == "table" then
                local items = {}
                for __, item in ipairs(value) do
                    if type(item) == "string" and item:find("%S") then
                        table.insert(items, item)
                    end
                end
                if #items > 0 then
                    return table.concat(items, ", ")
                end
            end
        end
    end
end

-- what a record says of its book: { title, author, extension, year, language, md5 }, as Anna's Archive's records
-- name them (in their metadata, or the file_unified_data of its own search index), or others' JSON
function TorrentIndex.fieldsOf(record)
    local parts = {}
    local source = type(record._source) == "table" and record._source or {}
    local candidates = { record.metadata, source.file_unified_data, record._source, record }
    for i = 1, 4 do
        local part = candidates[i]
        if type(part) == "table" then
            table.insert(parts, part)
        end
    end
    local extension = firstText(parts, { "extension", "extension_best", "format" })
    local md5 = firstText(parts, { "md5", "md5_reported", "md5_best" })
    return {
        title = firstText(parts, { "title", "title_best", "name" }),
        author = firstText(parts, { "author", "author_best", "authors", "creator" }),
        extension = extension and extension:lower():gsub("^%.", ""),
        year = firstText(parts, { "year", "year_best", "publication_year" }),
        language = firstText(parts, { "language", "language_best", "languages", "language_codes" }),
        md5 = md5 and #md5 == 32 and md5:match("^%x+$") and md5:lower() or nil,
    }
end

-- the keys a line may match files by, without reading it as JSON, as most lines are of other books; its md5s only
-- where with_md5s, as looking for them takes most of the time
local function keysIn(line, add, with_md5s)
    local aacid = line:match('"aacid"%s*:%s*"(aacid__[^"]+)"')
    if aacid then
        add("aacid:" .. aacid)
        local base, primary_id = TorrentIndex.parseAacid(aacid)
        if primary_id then
            add("id:" .. base .. "/" .. primary_id)
        end
    end
    if with_md5s then
        for hex in line:gmatch("%x+") do
            if #hex == 32 then
                add("md5:" .. hex:lower())
            end
        end
    end
end

-- the index of the torrent with the info hash: what's known of each of its files, by index, or an empty one; read
-- again where it's been saved or forgotten since (as once its library's removed, and the torrent added again)
function TorrentIndex.load(info_hash)
    local saved = lfs.attributes(TorrentFiles.indexPath(info_hash), "mode") == "file"
    local cached = loaded[info_hash]
    if cached and cached.saved == saved then
        return cached.entries
    end
    local data = saved and TorrentFiles.readIndex(info_hash)
    local index = data and Bencode.decode(data, { max_depth = 4 })
    local entries = {}
    for key, entry in pairs(type(index) == "table" and index or {}) do
        if tonumber(key) and type(entry) == "table" then
            entries[tonumber(key)] = entry
        end
    end
    loaded[info_hash] = { entries = entries, saved = saved }
    return entries
end

-- forget the index read, as once it's been imported in another process
function TorrentIndex.forget(info_hash)
    loaded[info_hash] = nil
end

-- read the metadata file at path into the index of the torrent with the info hash, adding to what was there: how many
-- of its files are known of, and how many it has, or nil and why not
function TorrentIndex.import(info_hash, path)
    local torrent, err = TorrentFiles.load(info_hash)
    if not torrent then
        return nil, err
    end
    local lines, open_err = ZstdLines.lines(path)
    if not lines then
        LogUtil.warn("could not read the metadata", path .. ":", open_err)
        return nil, _("the file couldn't be read")
    end
    local json = require("json")
    -- the files each key matches, and whether any is an md5 (once the files' are known, as looking for md5s takes
    -- most of the time, so those records give are only matched by in the import after)
    local files_by_key, count, with_md5s = {}, 0, false
    local function addKey(key, index)
        files_by_key[key] = files_by_key[key] or {}
        files_by_key[key][index] = true
    end
    TorrentIndex.forget(info_hash)
    local index = TorrentIndex.load(info_hash)
    for __, file in ipairs(torrent.files) do
        if not file.pad then
            count = count + 1
            local keys = keysOf(file)
            -- (and by the md5 imported before, so another file's records of its book are matched too)
            if index[file.index] and index[file.index].md5 then
                table.insert(keys, "md5:" .. index[file.index].md5)
            end
            for __, key in ipairs(keys) do
                addKey(key, file.index)
                with_md5s = with_md5s or key:find("^md5:") ~= nil
            end
        end
    end

    local read, matched = 0, 0
    local ok, read_err = pcall(function()
        for line in lines do
            read = read + 1
            local hits = {}
            keysIn(line, function(key)
                for file_index in pairs(files_by_key[key] or {}) do
                    hits[file_index] = true
                end
            end, with_md5s)
            if next(hits) then
                local decoded, record = pcall(json.decode, line)
                if decoded and type(record) == "table" then
                    local fields = TorrentIndex.fieldsOf(record)
                    for file_index in pairs(hits) do
                        local entry = index[file_index] or {}
                        for name, value in pairs(fields) do
                            -- (what's known kept, as a file's record may say less than its book's)
                            entry[name] = entry[name] or value
                        end
                        index[file_index] = entry
                    end
                end
            end
        end
    end)
    if not ok then
        LogUtil.warn("could not read the metadata", path, "after", read, "lines:", read_err)
        return nil, _("the file is damaged, or isn't one of metadata")
    end

    local saved = {}
    for file_index, entry in pairs(index) do
        saved[tostring(file_index)] = entry
        matched = matched + 1
    end
    local wrote, write_err = TorrentFiles.saveIndex(info_hash, Bencode.encode(saved))
    if not wrote then
        return nil, write_err
    end
    LogUtil.info("read", read, "lines of", path, "knowing of", matched, "of", count, "files of", info_hash)
    return matched, count
end

return TorrentIndex
