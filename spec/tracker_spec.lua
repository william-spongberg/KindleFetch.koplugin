local helper = require("helper")

-- asking trackers for a torrent's peers, over HTTP and UDP, here answered by fakes
describe("Tracker", function()
    local Tracker, Bencode, PeerWire
    local INFO_HASH = string.rep("\18\52", 10)
    local PEER_ID = "-KF0100-abcdefghijkl"

    -- peers as a compact list (BEP 23)
    local function compact(peers)
        local data = {}
        for __, peer in ipairs(peers) do
            data[#data + 1] = string.char(peer[1], peer[2], peer[3], peer[4], math.floor(peer[5] / 256), peer[5] % 256)
        end
        return table.concat(data)
    end

    -- a UDP tracker that answers as opts say: connection_id, error, silent (the times it says nothing first), and the
    -- requests it was sent
    local function udpTracker(opts)
        local tracker = { sent = {}, opts = opts or {} }
        tracker.udp = function()
            local sock, answer = {}, nil
            function sock.settimeout() end
            function sock.setpeername(_, host, port)
                tracker.host, tracker.port = host, port
                return 1
            end
            function sock.send(_, data)
                table.insert(tracker.sent, data)
                if (tracker.opts.silent or 0) >= #tracker.sent then
                    answer = nil
                    return #data
                end
                local transaction = data:sub(13, 16)
                if #data == 16 then
                    answer = PeerWire.uint32(0) .. data:sub(13, 16) .. (tracker.opts.connection_id or "CONNID01")
                elseif tracker.opts.error then
                    answer = PeerWire.uint32(3) .. transaction .. tracker.opts.error
                else
                    answer = PeerWire.uint32(PeerWire.readUint32(data, 9))
                        .. data:sub(13, 16)
                        .. PeerWire.uint32(1800)
                        .. PeerWire.uint32(3)
                        .. PeerWire.uint32(7)
                        .. compact({ { 203, 0, 113, 5, 51413 }, { 198, 51, 100, 7, 6881 } })
                end
                return #data
            end
            function sock.receive()
                local data = answer
                answer = nil
                return data, data == nil and "timeout" or nil
            end
            function sock.close() end
            return sock
        end
        return tracker
    end

    before_each(function()
        helper.reset()
        Tracker = require("util.tracker")
        Bencode = require("util.bencode")
        PeerWire = require("util.peerwire")
    end)

    after_each(helper.cleanup)

    it("asks an HTTP tracker, escaping the info hash, saying it has nothing to send", function()
        local url = Tracker.httpUrl("http://tracker.example/announce", INFO_HASH, PEER_ID, 1000)
        assert.are.equal(
            "http://tracker.example/announce?info_hash="
                .. string.rep("%124", 10)
                .. "&peer_id=-KF0100-abcdefghijkl"
                .. "&port=6881&uploaded=0&downloaded=0&left=1000&compact=1&numwant=50&event=started",
            url
        )
        assert.matches(
            "^http://t.example/a%?key=1&info_hash=",
            Tracker.httpUrl("http://t.example/a?key=1", "x", "y", 0)
        )
    end)

    it("reads the peers an HTTP tracker gives, as a compact list, dictionaries or IPv6", function()
        local peers, interval = Tracker.parseHttpAnswer(Bencode.encode({
            interval = 1800,
            peers = compact({ { 203, 0, 113, 5, 51413 } }),
            peers6 = string.rep("\0", 15) .. "\1" .. "\26\225",
        }))
        assert.are.same({ "203.0.113.5:51413", "[0:0:0:0:0:0:0:1]:6881" }, peers)
        assert.are.equal(1800, interval)

        peers = Tracker.parseHttpAnswer(Bencode.encode({
            peers = Bencode.list({ { ip = "198.51.100.7", port = 6881 }, { ip = "2001:db8::1", port = 6882 } }),
        }))
        assert.are.same({ "198.51.100.7:6881", "[2001:db8::1]:6882" }, peers)

        local none, err = Tracker.parseHttpAnswer(Bencode.encode({ ["failure reason"] = "unregistered torrent" }))
        assert.is_nil(none)
        assert.are.equal("unregistered torrent", err)
        assert.is_nil(Tracker.parseHttpAnswer("<html>404</html>"))
    end)

    it("announces to an HTTP tracker with the fetch given", function()
        local fetched
        local peers = Tracker.announce("https://tracker.example/announce", INFO_HASH, PEER_ID, 5, {
            fetch = function(url)
                fetched = url
                return Bencode.encode({ peers = compact({ { 192, 0, 2, 1, 80 } }) })
            end,
        })
        assert.are.same({ "192.0.2.1:80" }, peers)
        assert.matches("^https://tracker.example/announce%?info_hash=", fetched)

        local none, err = Tracker.announce("http://tracker.example/announce", INFO_HASH, PEER_ID, 5, {
            fetch = function()
                return nil, "could not resolve host"
            end,
        })
        assert.is_nil(none)
        assert.are.equal("could not resolve host", err)
    end)

    it("asks an HTTP tracker with KOReader's own HTTP by default, waiting less than for a site", function()
        helper.state.data_dir = helper.tmpdir("data")
        helper.run("mkdir -p " .. helper.quote(helper.state.data_dir .. "/settings"))
        local http = require("socket.http")
        local asked
        http.request = function(request)
            asked = { url = request.url, timeouts = helper.state.http_timeouts }
            request.sink(Bencode.encode({ peers = compact({ { 192, 0, 2, 1, 80 } }) }))
            return 1, 200, {}
        end
        assert.are.same({ "192.0.2.1:80" }, Tracker.announce("http://t.example/announce", INFO_HASH, PEER_ID, 5))
        assert.matches("^http://t.example/announce%?info_hash=", asked.url)
        assert.are.same({ Tracker.HTTP_ANSWER_TIMEOUT, Tracker.HTTP_TIMEOUT }, asked.timeouts)
    end)

    it("announces to a UDP tracker, connecting first", function()
        local tracker = udpTracker()
        local peers, interval = Tracker.announce(
            "udp://tracker.example:1337/announce",
            INFO_HASH,
            PEER_ID,
            2 ^ 33 + 5,
            { udp = tracker.udp }
        )
        assert.are.same({ "203.0.113.5:51413", "198.51.100.7:6881" }, peers)
        assert.are.equal(1800, interval)
        assert.are.equal("tracker.example", tracker.host)
        assert.are.equal(1337, tracker.port)

        local connect, announce = tracker.sent[1], tracker.sent[2]
        assert.are.equal("\0\0\4\23\39\16\25\128", connect:sub(1, 8))
        assert.are.equal(98, #announce)
        assert.are.equal("CONNID01", announce:sub(1, 8))
        assert.are.equal(INFO_HASH, announce:sub(17, 36))
        assert.are.equal(PEER_ID, announce:sub(37, 56))
        -- (what's left, over 4 GiB, as 8 bytes)
        assert.are.equal("\0\0\0\2\0\0\0\5", announce:sub(65, 72))
        assert.are.equal("\26\225", announce:sub(97, 98))
    end)

    it("asks a UDP tracker again when it says nothing, and says when it turns the torrent down", function()
        local tracker = udpTracker({ silent = 1 })
        local peers = Tracker.announce("udp://tracker.example:1337", INFO_HASH, PEER_ID, 0, { udp = tracker.udp })
        assert.are.equal(2, #peers)
        assert.are.equal(3, #tracker.sent)

        tracker = udpTracker({ silent = 2 })
        local none, err = Tracker.announce("udp://tracker.example:1337", INFO_HASH, PEER_ID, 0, { udp = tracker.udp })
        assert.is_nil(none)
        assert.are.equal("timeout", err)

        tracker = udpTracker({ error = "torrent not registered" })
        none, err = Tracker.announce("udp://tracker.example:1337", INFO_HASH, PEER_ID, 0, { udp = tracker.udp })
        assert.is_nil(none)
        assert.are.equal("torrent not registered", err)
    end)

    it("turns down a tracker it can't ask", function()
        local none = Tracker.announce("wss://tracker.example", INFO_HASH, PEER_ID, 0)
        assert.is_nil(none)
    end)
end)
