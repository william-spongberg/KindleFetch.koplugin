local helper = require("helper")
local fixtures = require("fixtures")
local FakePeer = require("fakepeer")

-- downloading a file of a torrent from a fake peer seeding the Calibre-like fixture, whose files share pieces
describe("TorrentDownload", function()
    local TorrentDownload, TorrentMeta, PeerWire, CurlUtil, torrent, content, data_dir, part_path, headers_file, clock
    local ADDRESS = "192.168.1.10:6881"

    -- the file in the torrent at path, and its bytes
    local function fileAt(path)
        for __, file in ipairs(torrent.files) do
            if TorrentMeta.pathText(file) == path then
                return file, content:sub(file.offset + 1, file.offset + file.length)
            end
        end
    end
    local PRIDE = "Jane Austen/Pride and Prejudice (1)/Pride and Prejudice - Jane Austen.epub"

    -- download the file at path from peers (by address, see FakePeer.network), with opts: the exit code
    local function download(path, peers, opts)
        opts = opts or {}
        opts.peers = opts.peers or { ADDRESS }
        opts.peer_id = PeerWire.peerId()
        opts.stall_time = 30
        opts.headers_file = headers_file
        local socket = FakePeer.socketModule(peers, opts.network)
        opts.network = nil
        clock = socket.clock
        opts.tcp, opts.select, opts.clock = socket.tcp, socket.select, socket.gettime
        return TorrentDownload.download(torrent, (fileAt(path)), part_path, opts)
    end

    -- a peer seeding the torrent, with opts (see FakePeer.new)
    local function seeder(opts)
        return FakePeer.new(torrent, content, opts)
    end

    -- the pieces asked for, in order, each once
    local function piecesAsked(peer)
        local pieces, seen = {}, {}
        for __, request in ipairs(peer.requests) do
            if not seen[request.piece] then
                seen[request.piece] = true
                table.insert(pieces, request.piece)
            end
        end
        return pieces
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        helper.run("mkdir -p " .. helper.quote(data_dir .. "/settings"))
        part_path = data_dir .. "/book.epub.part"
        headers_file = data_dir .. "/headers"
        TorrentDownload = require("util.torrentdownload")
        TorrentMeta = require("util.torrentmeta")
        PeerWire = require("util.peerwire")
        CurlUtil = require("util.curlutil")
        torrent = TorrentMeta.parse(fixtures.torrent("calibre"))
        local parts = {}
        for __, file in ipairs(torrent.files) do
            table.insert(parts, fixtures.torrentFile(TorrentMeta.pathText(file), file.length))
        end
        content = table.concat(parts)
    end)

    after_each(helper.cleanup)

    it("downloads a book within one piece, keeping only its bytes", function()
        local peer = seeder()
        local path = "Jane Austen/Pride and Prejudice (1)/metadata.opf"
        assert.are.equal(TorrentDownload.OK, download(path, { [ADDRESS] = peer }))
        assert.are.equal(select(2, fileAt(path)), helper.readFile(part_path))
        assert.are.same({ 1 }, piecesAsked(peer))
        -- a block at a time, as most clients take no more
        for __, request in ipairs(peer.requests) do
            assert.is_true(request.length <= 16384)
        end
        -- saying how big it is as curl would, for the progress
        assert.are.equal(1500, CurlUtil.getDownloadSize(headers_file))
        -- only having said it wants the pieces, and never that it has any
        assert.are.equal(PeerWire.INTERESTED, peer.sent[1].id)
        assert.is_true(peer.disconnected)
    end)

    it("downloads a book over several pieces, which it shares with the books beside it", function()
        local peer = seeder()
        assert.are.equal(TorrentDownload.OK, download(PRIDE, { [ADDRESS] = peer }))
        assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))
        assert.are.same({ 1, 2, 3, 4 }, piecesAsked(peer))
    end)

    it("asks for the next blocks before the last have arrived", function()
        local peer = seeder()
        download(PRIDE, { [ADDRESS] = peer })
        assert.is_true(peer.pipelined > 0)
    end)

    it("downloads a piece again when it doesn't match its hash, giving up after a few tries", function()
        local peer = seeder({ corrupt = { [2] = 1 } })
        assert.are.equal(TorrentDownload.OK, download(PRIDE, { [ADDRESS] = peer }))
        assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))

        peer = seeder({ corrupt = { [2] = 10 } })
        assert.are.equal(TorrentDownload.BAD_PIECES, download(PRIDE, { [ADDRESS] = peer }))
        assert.are.equal(TorrentDownload.MAX_BAD_PIECES, peer.corrupted[2])
    end)

    -- as a peer forgets what it was asked for once it chokes
    it("asks again for what didn't arrive, once the peer unchokes after choking partway through a piece", function()
        local peer = seeder({ choke_after = 2 })
        assert.are.equal(TorrentDownload.OK, download(PRIDE, { [ADDRESS] = peer }))
        assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))
    end)

    it("carries on from a .part that ends partway through a piece, from the piece it ends in", function()
        local pride = select(2, fileAt(PRIDE))
        helper.writeFile(part_path, pride:sub(1, 30000))
        local peer = seeder()
        assert.are.equal(TorrentDownload.OK, download(PRIDE, { [ADDRESS] = peer }, { resume = true }))
        assert.are.equal(pride, helper.readFile(part_path))
        assert.are.same({ 3, 4 }, piecesAsked(peer))
        -- with the size of the whole book, as Transfer shows how much of it has arrived
        assert.are.equal(50000, CurlUtil.getDownloadSize(headers_file))
    end)

    it("starts again, rather than carrying on, where it isn't asked to carry on, or the .part is too big", function()
        helper.writeFile(part_path, "old")
        assert.are.equal(TorrentDownload.OK, download(PRIDE, { [ADDRESS] = seeder() }))
        assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))

        helper.writeFile(part_path, string.rep("x", 60000))
        assert.are.equal(TorrentDownload.OK, download(PRIDE, { [ADDRESS] = seeder() }, { resume = true }))
        assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))
    end)

    it("says when the peer doesn't have a piece of the book", function()
        assert.are.equal(
            TorrentDownload.MISSING_PIECE,
            download(PRIDE, { [ADDRESS] = seeder({ missing = { [3] = true } }) })
        )
    end)

    it("tries each of the peers in turn until one answers", function()
        local peer = seeder()
        local peers = { "192.168.1.9:6881", ADDRESS }
        assert.are.equal(TorrentDownload.OK, download(PRIDE, { [ADDRESS] = peer }, { peers = peers }))
    end)

    it("says why none of the peers could be downloaded from", function()
        assert.are.equal(TorrentDownload.UNREACHABLE, download(PRIDE, {}))
        assert.are.equal(TorrentDownload.UNREACHABLE, download(PRIDE, { [ADDRESS] = seeder({ refuse = true }) }))
        assert.are.equal(
            TorrentDownload.WRONG_TORRENT,
            download(PRIDE, { [ADDRESS] = seeder({ info_hash = string.rep("\1", 20) }) })
        )
        assert.are.equal(TorrentDownload.WRONG_TORRENT, download(PRIDE, { [ADDRESS] = seeder({ not_seeding = true }) }))
    end)

    it("connects again when the connection drops, then says it dropped", function()
        local peer = seeder({ close_after = 3 })
        assert.are.equal(TorrentDownload.DROPPED, download(PRIDE, { [ADDRESS] = peer }))
        -- keeping what arrived, to carry on from
        -- (the 3 pieces holding its first 41036 bytes, from byte 24500 of the torrent)
        assert.are.equal(select(2, fileAt(PRIDE)):sub(1, 16384 * 4 - 24500), helper.readFile(part_path))
    end)

    it("says it stalled when the peer sends nothing, as when it never unchokes", function()
        assert.are.equal(TorrentDownload.STALLED, download(PRIDE, { [ADDRESS] = seeder({ never_unchoke = true }) }))
    end)

    describe("from several peers", function()
        local OTHER = "203.0.113.5:51413"

        it("downloads from each at once, asking each for the pieces it has", function()
            local first = seeder({ missing = { [3] = true, [4] = true } })
            local second = seeder({ missing = { [1] = true, [2] = true } })
            local peers = { [ADDRESS] = first, [OTHER] = second }
            assert.are.equal(TorrentDownload.OK, download(PRIDE, peers, { peers = { ADDRESS, OTHER } }))
            assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))
            assert.are.same({ 1, 2 }, piecesAsked(first))
            assert.are.same({ 3, 4 }, piecesAsked(second))
        end)

        it("drops one that keeps sending damaged pieces, downloading them from the others", function()
            local damaging = seeder({ corrupt = { [2] = 10 } })
            local peers = { [ADDRESS] = damaging, [OTHER] = seeder() }
            assert.are.equal(TorrentDownload.OK, download(PRIDE, peers, { peers = { ADDRESS, OTHER } }))
            assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))
            assert.is_true(damaging.disconnected)
        end)

        it("asks the trackers for peers, once those given can't be downloaded from", function()
            local announced = {}
            local function announce(url, info_hash, peer_id, left)
                table.insert(announced, { url = url, info_hash = info_hash, peer_id = peer_id, left = left })
                return url == "udp://second.example:1337" and { OTHER, ADDRESS } or nil, "timeout"
            end
            local trackers = { "http://first.example/announce", "udp://second.example:1337" }
            assert.are.equal(
                TorrentDownload.OK,
                download(PRIDE, { [OTHER] = seeder() }, { trackers = trackers, announce = announce })
            )
            assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))
            assert.are.equal(2, #announced)
            assert.are.equal(require("util.torrentmeta").fromHex(torrent.info_hash), announced[1].info_hash)
            assert.are.equal(50000, announced[1].left)

            -- not while the peer given is sending, as the trackers would then see the e-reader
            announced = {}
            assert.are.equal(
                TorrentDownload.OK,
                download(PRIDE, { [ADDRESS] = seeder() }, { trackers = trackers, announce = announce })
            )
            assert.are.same({}, announced)

            -- and with none given, straight away
            assert.are.equal(
                TorrentDownload.OK,
                download(PRIDE, { [OTHER] = seeder() }, { peers = {}, trackers = trackers, announce = announce })
            )
            assert.are.equal(2, #announced)
        end)

        -- as most of a public torrent's peers can't be reached, each taking a while to give up on
        it("tries several peers at once, asking the next tracker only once none is being waited for", function()
            local peers = { [OTHER] = seeder() }
            local silent = {}
            for i = 1, 12 do
                silent[i] = "198.51.100." .. i .. ":6881"
                peers[silent[i]] = FakePeer.SILENT
            end
            local announced_at = {}
            local function announce(url)
                table.insert(announced_at, clock.now)
                return url == "udp://first.example:1" and silent or { OTHER }
            end
            -- how many are connecting at once, at the most
            local open, most = {}, 0
            local function onConnect(address, sock)
                if peers[address] ~= FakePeer.SILENT then
                    return
                end
                open[sock] = true
                local count = 0
                for each in pairs(open) do
                    count = count + (each.closed and 0 or 1)
                end
                most = math.max(most, count)
            end
            local code = download(PRIDE, peers, {
                peers = {},
                trackers = { "udp://first.example:1", "http://second.example/announce" },
                announce = announce,
                network = { on_connect = onConnect },
            })
            assert.are.equal(TorrentDownload.OK, code)
            assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))
            assert.are.equal(TorrentDownload.MAX_CONNECTING, most)
            -- the second asked once the first's peers had all been given up on, ten then two, as they'd time out while
            -- it was waited for
            assert.are.equal(0, announced_at[1])
            assert.is_true(announced_at[2] >= 2 * require("util.peerconnection").CONNECT_TIMEOUT, announced_at[2])
        end)

        -- as a busy one only sends to a peer that never uploads in turns
        it("waits longer for a peer a tracker gave to unchoke, asking the next tracker meanwhile", function()
            local busy = seeder({ never_unchoke = true })
            local function announce()
                return { OTHER }
            end
            local code = download(PRIDE, { [OTHER] = busy }, {
                peers = {},
                trackers = { "http://t.example/a" },
                announce = announce,
            })
            assert.are.equal(TorrentDownload.STALLED, code)
            assert.is_true(clock.now >= TorrentDownload.PUBLIC_UNCHOKE_TIME, clock.now)
            -- (and the user's own computer not as long)
            assert.are.equal(TorrentDownload.STALLED, download(PRIDE, { [ADDRESS] = seeder({ never_unchoke = true }) }))
            assert.is_true(clock.now < TorrentDownload.PUBLIC_UNCHOKE_TIME, clock.now)

            local function announceBoth(url)
                return url == "http://t.example/a" and { ADDRESS } or { OTHER }
            end
            code = download(PRIDE, { [ADDRESS] = seeder({ never_unchoke = true }), [OTHER] = seeder() }, {
                peers = {},
                trackers = { "http://t.example/a", "udp://t.example:1" },
                announce = announceBoth,
            })
            assert.are.equal(TorrentDownload.OK, code)
            assert.is_true(clock.now < TorrentDownload.PUBLIC_UNCHOKE_TIME, clock.now)
        end)

        it("says none could be reached once the trackers have given none that can be", function()
            local function announce()
                return { "198.51.100.1:6881", "198.51.100.2:6881" }
            end
            local code = download(PRIDE, {}, { peers = {}, trackers = { "http://t.example/a" }, announce = announce })
            assert.are.equal(TorrentDownload.UNREACHABLE, code)
        end)
    end)

    it("says when the book can't be written", function()
        part_path = data_dir .. "/missing/book.epub.part"
        assert.are.equal(TorrentDownload.WRITE_FAILED, download(PRIDE, { [ADDRESS] = seeder() }))
    end)

    it("downloads in a process of its own, followed as curl's downloads are", function()
        local peer = seeder()
        local file = fileAt(PRIDE)
        local socket = FakePeer.socketModule({ [ADDRESS] = peer })
        local pid, exit_file = TorrentDownload.start(torrent, file.index, part_path, {
            peers = { ADDRESS },
            stall_time = 30,
            headers_file = headers_file,
            tcp = socket.tcp,
            select = socket.select,
            clock = socket.gettime,
        })
        assert.are.equal(helper.state.subprocesses[1], pid)
        assert.are.equal(0, require("util.backgroundprocess").getExitCode(exit_file))
        assert.are.equal(select(2, fileAt(PRIDE)), helper.readFile(part_path))
    end)
end)
