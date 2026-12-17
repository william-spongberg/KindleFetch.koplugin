describe("ZstdLines", function()
    local helper = require("helper")
    local dir
    local ZstdLines

    before_each(function()
        helper.reset()
        dir = helper.tmpdir("zstd")
        ZstdLines = require("util.zstdlines")
    end)

    -- every line ZstdLines reads from path
    local function readAll(path)
        local lines = {}
        for line in assert(ZstdLines.lines(path)) do
            table.insert(lines, line)
        end
        return lines
    end

    it("reads each line of a file compressed with zstd, many times bigger than what's read at a time", function()
        local expected = {}
        for i = 1, 40000 do
            -- (some lines longer than what's decompressed at a time)
            table.insert(expected, i % 5000 == 0 and string.rep("long", 50000) or string.format('{"n":%d}', i))
        end
        local plain = dir .. "/lines.jsonl"
        helper.writeFile(plain, table.concat(expected, "\n"))
        helper.run(string.format("zstd -q -f %q -o %q.zst", plain, plain))
        assert.are.same(expected, readAll(plain .. ".zst"))
    end)

    it("reads a file that isn't compressed as it is", function()
        local plain = dir .. "/lines.jsonl"
        helper.writeFile(plain, "a\nb\n\nc")
        assert.are.same({ "a", "b", "", "c" }, readAll(plain))
    end)

    -- as Anna's Archive's .jsonl.seekable.zst files are, which end in a skippable frame holding where each starts
    it("reads each of several zstd frames, skipping those that aren't text", function()
        local path = dir .. "/parts.seekable.zst"
        helper.writeFile(dir .. "/a", "one\ntw")
        helper.writeFile(dir .. "/b", "o\nthree\n")
        helper.writeFile(dir .. "/seek", "\94\42\77\24\4\0\0\0seek")
        helper.run(string.format("zstd -q -f %q/a %q/b", dir, dir))
        helper.run(string.format("cat %q/a.zst %q/b.zst %q/seek > %q", dir, dir, dir, path))
        assert.are.same({ "one", "two", "three" }, readAll(path))
    end)

    it("stops at a file that ends part of the way through", function()
        local plain = dir .. "/lines.jsonl"
        local lines = {}
        for i = 1, 10000 do
            table.insert(lines, string.format('{"n":%d}', i * 7919 % 10007))
        end
        helper.writeFile(plain, table.concat(lines, "\n"))
        helper.run(string.format("zstd -q -f %q && head -c 2000 %q.zst > %q.cut", plain, plain, plain))
        assert.has_error(function()
            readAll(plain .. ".cut")
        end, "the file ends part of the way through")
    end)

    it("says when the file can't be opened, and stops at a damaged one", function()
        local none, err = ZstdLines.lines(dir .. "/missing.zst")
        assert.is_nil(none)
        assert.matches("can't open", err)
        local damaged = dir .. "/damaged.zst"
        helper.writeFile(damaged, "\40\181\47\253" .. string.rep("\255", 64))
        assert.has_error(function()
            readAll(damaged)
        end)
    end)
end)
