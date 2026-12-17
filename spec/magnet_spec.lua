local helper = require("helper")

-- magnet links, naming a torrent by its info hash, with the address of a peer seeding it (see BEP 9)
describe("Magnet", function()
    local Magnet

    before_each(function()
        helper.reset()
        Magnet = require("util.magnet")
    end)

    after_each(helper.cleanup)

    it("reads the info hash, name, trackers and peers", function()
        local magnet = assert(
            Magnet.parse(
                "magnet:?xt=urn:btih:06FDC786BE6E8F9E4FF808F5F80FC5FFF71C662D&dn=My+Books%20%C3%A9"
                    .. "&tr=http%3A%2F%2Ftracker.example%2Fannounce&x.pe=192.168.1.10:6881&x.pe=%5B%3A%3A1%5D%3A6881"
                    .. "&x.pe=nonsense"
            )
        )
        assert.are.equal("06fdc786be6e8f9e4ff808f5f80fc5fff71c662d", magnet.info_hash)
        assert.are.equal("My Books é", magnet.name)
        assert.are.same({ "http://tracker.example/announce" }, magnet.trackers)
        assert.are.same({ "192.168.1.10:6881", "[::1]:6881" }, magnet.peers)
    end)

    it("reads an info hash written in base32, as older links have it", function()
        local magnet = assert(Magnet.parse("magnet:?xt=urn:btih:A364PBV6N2HZ4T7YBD27QD6F773RYZRN"))
        assert.are.equal("06fdc786be6e8f9e4ff808f5f80fc5fff71c662d", magnet.info_hash)
    end)

    -- as qBittorrent's are for a hybrid torrent, with its v1 and v2 hashes
    it("reads the v1 info hash where there are several topics", function()
        local magnet = assert(
            Magnet.parse(
                "magnet:?xt=urn:btmh:1220280e5e69802568dd132dd24a5bfe16d03e9486fa04265b612f7b331bdba7514d"
                    .. "&xt=urn:btih:68dcd87970c970722f6f0fb3953443c7cc514946"
            )
        )
        assert.are.equal("68dcd87970c970722f6f0fb3953443c7cc514946", magnet.info_hash)
    end)

    it("says when a link isn't one it can use", function()
        local magnet, err = Magnet.parse("https://example.com/book.torrent")
        assert.is_nil(magnet)
        assert.matches("isn't a magnet link", err)

        magnet, err = Magnet.parse("magnet:?dn=Books")
        assert.is_nil(magnet)
        assert.matches("doesn't say which torrent", err)

        magnet, err = Magnet.parse("magnet:?xt=urn:btih:1234")
        assert.is_nil(magnet)
        assert.matches("doesn't say which torrent", err)

        magnet, err = Magnet.parse("magnet:?xt=urn:btmh:1220280e5e69802568dd132dd24a5bfe16d03e9486fa04265b612f")
        assert.is_nil(magnet)
        assert.matches("v1 or hybrid", err)
    end)

    it("tells a peer's address, and splits it into its host and port", function()
        for __, address in ipairs({ "192.168.1.10:6881", "nas.local:51413", "[fe80::1]:6881", "localhost:1" }) do
            assert.is_true(Magnet.isPeerAddress(address), address)
        end
        for __, address in ipairs({ "192.168.1.10", ":6881", "host:0", "host:65536", "a b:1", "[::1]", 6881 }) do
            assert.is_false(Magnet.isPeerAddress(address), tostring(address))
        end
        assert.are.same({ "192.168.1.10", 6881 }, { Magnet.splitPeerAddress("192.168.1.10:6881") })
        assert.are.same({ "fe80::1", 6881 }, { Magnet.splitPeerAddress("[fe80::1]:6881") })
    end)
end)
