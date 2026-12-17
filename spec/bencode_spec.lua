local helper = require("helper")

-- the format of torrents and of what BitTorrent's peers send each other (see BEP 3)
describe("Bencode", function()
    local Bencode

    before_each(function()
        helper.reset()
        Bencode = require("util.bencode")
    end)

    after_each(helper.cleanup)

    it("reads integers, strings, lists and dictionaries", function()
        assert.are.equal(42, Bencode.decode("i42e"))
        assert.are.equal(-7, Bencode.decode("i-7e"))
        assert.are.equal(0, Bencode.decode("i0e"))
        assert.are.equal("spam", Bencode.decode("4:spam"))
        assert.are.equal("", Bencode.decode("0:"))
        assert.are.same({ "spam", 3, {} }, Bencode.decode("l4:spami3elee"))
        assert.are.same({ cow = "moo", list = { 1, 2 } }, Bencode.decode("d3:cow3:moo4:listli1ei2eee"))
        -- with whatever bytes a string holds, as a torrent's piece hashes are
        assert.are.equal("\0\255:e", Bencode.decode("4:\0\255:e"))
        -- and integers up to what Lua's numbers hold exactly, as a big torrent's offsets are past 2^32
        assert.are.equal(999999999999999, Bencode.decode("i999999999999999e"))
    end)

    it("writes them back as they were read", function()
        for __, encoded in ipairs({
            "i42e",
            "i-7e",
            "4:spam",
            "l4:spami3ee",
            "d3:cow3:moo4:listli1ei2eee",
            "d1:ad1:bd1:cleeee",
            "d8:announce3:url4:infod6:lengthi1024e4:name4:book12:piece lengthi16384e6:pieces20:"
                .. string.rep("x", 20)
                .. "ee",
        }) do
            assert.are.equal(encoded, Bencode.encode((Bencode.decode(encoded))))
        end
    end)

    it("writes a dictionary's keys in the order of their bytes, as the specification says", function()
        assert.are.equal("d1:Ai1e1:ai2e2:aai3e1:bi4ee", Bencode.encode({ b = 4, aa = 3, a = 2, A = 1 }))
        assert.are.equal("d1:md11:ut_metadatai1eee", Bencode.encode({ m = { ut_metadata = 1 } }))
        -- and an empty table as a dictionary, unless it's marked as a list
        assert.are.equal("de", Bencode.encode({}))
        assert.are.equal("le", Bencode.encode(Bencode.list()))
    end)

    it("won't write what bencode can't hold", function()
        assert.has_error(function()
            Bencode.encode(1.5)
        end)
        assert.has_error(function()
            Bencode.encode({ [true] = 1 })
        end)
        assert.has_error(function()
            Bencode.encode(function() end)
        end)
    end)

    -- as a torrent's info hash is the hash of its info dictionary's bytes as they were written
    it("says where each dictionary's bytes are, where asked", function()
        local data = "d4:infod6:lengthi5e4:name1:xe4:spam3:egge"
        local spans = {}
        local value, next_pos = Bencode.decode(data, { spans = spans })
        assert.are.equal(#data + 1, next_pos)
        assert.are.equal("d6:lengthi5e4:name1:xe", data:sub(spans[value.info][1], spans[value.info][2]))
        assert.are.equal(data, data:sub(spans[value][1], spans[value][2]))
    end)

    -- as BEP 9 sends a piece of a torrent's metadata after a dictionary saying which piece it is
    it("says where the value ended, where bytes after it are allowed", function()
        local value, next_pos = Bencode.decode("d8:msg_typei1e5:piecei0eeRAW BYTES", { trailing = true })
        assert.are.same({ msg_type = 1, piece = 0 }, value)
        assert.are.equal("RAW BYTES", ("d8:msg_typei1e5:piecei0eeRAW BYTES"):sub(next_pos))

        local nothing, err = Bencode.decode("i1eextra")
        assert.is_nil(nothing)
        assert.matches("more after the value", err)
    end)

    it("starts where it's asked to", function()
        assert.are.equal("spam", Bencode.decode("xx4:spam", { start = 3 }))
    end)

    -- as what's read can come from anyone on the network
    it("turns down anything malformed, saying where", function()
        for encoded, why in pairs({
            [""] = "nothing",
            ["x"] = "isn't bencode",
            ["i42"] = "unfinished integer",
            ["ie"] = "isn't one",
            ["i4x2e"] = "isn't one",
            ["i03e"] = "leading zero",
            ["i-0e"] = "leading zero",
            ["i1234567890123456e"] = "too big",
            ["5:spam"] = "cut short",
            ["4spam"] = "unfinished string",
            ["04:spam"] = "leading zero",
            ["l4:spam"] = "unfinished list",
            ["d3:cow3:moo"] = "unfinished dictionary",
            ["di1e3:mooe"] = "isn't a string",
            ["d3:cow3:moo3:cat3:mewe"] = "out of order",
            ["d3:cow3:moo3:cow3:mooe"] = "out of order",
            ["d3:cowe"] = "isn't bencode",
        }) do
            local value, err = Bencode.decode(encoded)
            assert.is_nil(value, encoded)
            assert.matches(why, err, 1, true)
            assert.matches("at byte %d+", err)
        end
        assert.is_nil(Bencode.decode(nil))
    end)

    it("turns down strings longer than it's told to take, and values nested too deep", function()
        assert.is_nil(Bencode.decode("4:spam", { max_string = 3 }))
        assert.are.equal("spa", Bencode.decode("3:spa", { max_string = 3 }))

        local deep = string.rep("l", 65) .. string.rep("e", 65)
        local value, err = Bencode.decode(deep)
        assert.is_nil(value)
        assert.matches("nested too deep", err)
        assert.is_not_nil(Bencode.decode(string.rep("l", 64) .. string.rep("e", 64)))
        assert.is_nil(Bencode.decode("lli1eee", { max_depth = 2 }))
    end)
end)
