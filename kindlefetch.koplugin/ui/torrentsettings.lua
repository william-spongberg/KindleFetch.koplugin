local MultiInputDialog = require("ui/widget/multiinputdialog")
local PathChooser = require("ui/widget/pathchooser")
local UIManager = require("ui/uimanager")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local KindleFetchSettings = require("settings.settings")
local Libraries = require("api.libraries")
local BackgroundTask = require("ui.backgroundtask")
local TorrentMeta = require("util.torrentmeta")
local TorrentMetadata = require("util.torrentmetadata")
local TorrentIndex = require("util.torrentindex")
local Magnet = require("util.magnet")
local HttpUtil = require("util.httputil")
local Errors = require("util.errors")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local StringUtil = require("util.stringutil")
local T = require("ffi/util").template
local _ = require("gettext")

-- adding a torrent seeded from the user's own computer as a library (see TorrentSearch), and editing one
local TorrentSettings = {}

local ADDRESS_HINT = _("Your computer's address and port, e.g. 192.168.1.10:6881")
local ADDRESS_NEEDED =
    _("Enter your computer's address, and the port its torrent app listens on, e.g. 192.168.1.10:6881")
-- said when the torrent's trackers are turned on, as others in the torrent then see the device
local TRACKERS_ON = _(
    "Peers will also be found with the torrent's trackers, where your computer can't be downloaded from. "
        .. "Others in the torrent, and its trackers, will see this e-reader's internet address."
)

-- the button turning the torrent's trackers on or off (see SavedLibrary), saying which they are
local function trackersText(on)
    return on and _("Use the torrent's trackers: on") or _("Use the torrent's trackers: off")
end

-- the addresses typed in, or none where there are none and the trackers find peers: the peers, or nil where they
-- need saying again
local function typedPeers(text, trackers)
    if trackers and StringUtil.trim(text or "") == "" then
        return {}
    end
    return TorrentSettings.parsePeers(text)
end

-- the addresses typed in, each host:port, separated by commas or spaces, or nil where any isn't one or there are none
function TorrentSettings.parsePeers(text)
    local peers = {}
    for address in (text or ""):gmatch("[^,%s]+") do
        if not Magnet.isPeerAddress(address) then
            return nil
        end
        table.insert(peers, address)
    end
    return #peers > 0 and peers or nil
end

-- the metainfo in the .torrent file at path, or nil and why not
local function readTorrentFile(path)
    local file = io.open(path, "rb")
    if not file then
        LogUtil.warn("could not open the torrent", path)
        return nil, _("the .torrent file couldn't be read")
    end
    -- (no more than a torrent can be, see TorrentMeta)
    local data = file:read(TorrentMeta.MAX_SIZE + 1)
    file:close()
    return data or ""
end

-- choose a .torrent file on the device, then on_chosen(path)
local function chooseTorrentFile(on_chosen)
    UIManager:show(PathChooser:new {
        select_directory = false,
        select_file = true,
        file_filter = function(name)
            return name:lower():find("%.torrent$") ~= nil
        end,
        path = KindleFetchSettings:getDownloadDir(),
        onConfirm = on_chosen,
    })
end

-- fetch the .torrent file for the magnet link from peers in a process of its own, so KOReader isn't held up, called off
-- with the message shown (see BackgroundTask.withMessage), asking its trackers for more peers where trackers: the
-- .torrent file, or nil and why not
local function fetchTorrent(magnet, peers, trackers)
    local info_hash = magnet.info_hash
    local completed, data, err = Trapper:dismissableRunInSubprocess(function()
        return TorrentMetadata.fetch(info_hash, peers, { trackers = magnet.trackers, ask_trackers = trackers })
    end, HttpUtil.getTrapWidget())
    if not completed then
        return nil, Errors.CANCELLED
    elseif not data and not err then
        LogUtil.warn("fetching the metadata of", info_hash, "stopped without saying why")
        return nil, Errors.UNEXPECTED
    end
    return data, err
end

-- add the torrent in data, seeded from peers, as name, saying so, then on_added(); or say why not and ask again
local function addTorrent(data, peers, name, on_added, typed)
    local library, err = Libraries.addTorrent(data, peers, name, typed.trackers)
    if not library then
        NotifyUtil.error(T(_("The library couldn't be added: %1"), err))
        TorrentSettings.add(on_added, typed)
        return
    end
    NotifyUtil.info(T(_("Added %1, which is searched with the sites ticked in the search box"), library.name))
    if on_added then
        on_added()
    end
end

-- add the torrent of the magnet link, its details fetched from the computers seeding it (see TorrentMetadata), as
-- addTorrent does
local function addMagnet(link, peers, name, on_added, typed)
    local magnet, err = Magnet.parse(link)
    if not magnet then
        NotifyUtil.error(T(_("The library couldn't be added: %1"), err))
        TorrentSettings.add(on_added, typed)
        return
    end
    NetworkMgr:runWhenConnected(function()
        BackgroundTask.withMessage(
            "fetching a torrent's details",
            typed.trackers and _("Fetching the torrent's details from its peers...")
                or _("Fetching the torrent's details from your computer..."),
            function()
                return fetchTorrent(magnet, peers, typed.trackers)
            end,
            function(data, fetch_err)
                if fetch_err == Errors.CANCELLED then
                    LogUtil.info("fetching a torrent's details was called off")
                    TorrentSettings.add(on_added, typed)
                    return
                elseif not data then
                    NotifyUtil.error(T(_("The library couldn't be added: %1"), fetch_err))
                    TorrentSettings.add(on_added, typed)
                    return
                end
                addTorrent(data, peers, name ~= "" and name or magnet.name, on_added, typed)
            end
        )
    end)
end

-- ask for the torrent (a magnet link, or a .torrent file chosen) and the computer seeding it, then add it (see
-- Libraries.addTorrent); fields are what was typed before, and fields.trackers whether its trackers are to be used
function TorrentSettings.add(on_added, fields)
    fields = fields or {}
    local dialog
    -- what was typed, with whether the trackers are to be used
    local function typedFields()
        local typed = dialog:getFields()
        typed.trackers = fields.trackers
        return typed
    end
    dialog = MultiInputDialog:new {
        title = _("Add a torrent"),
        fields = {
            { text = fields[1] or "", hint = _("A magnet link, or the .torrent file chosen below") },
            { text = fields[2] or "", hint = ADDRESS_HINT },
            { text = fields[3] or "", hint = _("Name, or leave it empty for the torrent's") },
        },
        buttons = {
            {
                {
                    text = _("Choose .torrent file…"),
                    callback = function()
                        local typed = typedFields()
                        dialog:onCloseKeyboard()
                        chooseTorrentFile(function(path)
                            -- (asked again with the file in place of what was typed)
                            UIManager:close(dialog)
                            TorrentSettings.add(on_added, { path, typed[2], typed[3], trackers = typed.trackers })
                        end)
                    end,
                },
            },
            {
                {
                    text = trackersText(fields.trackers),
                    callback = function()
                        local typed = typedFields()
                        typed.trackers = not fields.trackers or nil
                        UIManager:close(dialog)
                        TorrentSettings.add(on_added, typed)
                        -- (over the dialog, until it's dismissed, as it mustn't be missed)
                        if typed.trackers then
                            NotifyUtil.message(TRACKERS_ON)
                        end
                    end,
                },
            },
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Add"),
                    is_enter_default = true,
                    callback = function()
                        local typed = typedFields()
                        local source = StringUtil.trim(typed[1])
                        local peers = typedPeers(typed[2], typed.trackers)
                        if source == "" then
                            NotifyUtil.info(_("Enter the torrent's magnet link, or choose its .torrent file"))
                            return
                        elseif not peers then
                            NotifyUtil.info(ADDRESS_NEEDED)
                            return
                        end
                        UIManager:close(dialog)
                        if source:lower():find("^magnet:") then
                            addMagnet(source, peers, StringUtil.trim(typed[3]), on_added, typed)
                            return
                        end
                        local data, err = readTorrentFile(source)
                        if not data then
                            NotifyUtil.error(T(_("The library couldn't be added: %1"), err))
                            TorrentSettings.add(on_added, typed)
                            return
                        end
                        addTorrent(data, peers, typed[3], on_added, typed)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- put the torrent in the .torrent file at path in place of the library's, saying so, then on_changed()
local function replaceTorrent(library, path, on_changed)
    local data, err = readTorrentFile(path)
    local ok
    if data then
        ok, err = Libraries.replaceTorrent(library, data)
    end
    if not ok then
        NotifyUtil.error(T(_("The torrent couldn't be replaced: %1"), err))
        return
    end
    NotifyUtil.info(T(_("Replaced the torrent of %1"), library.name))
    if on_changed then
        on_changed()
    end
end

-- choose a metadata file on the device (see TorrentIndex), then on_chosen(path)
local function chooseMetadataFile(on_chosen)
    UIManager:show(PathChooser:new {
        select_directory = false,
        select_file = true,
        file_filter = function(name)
            name = name:lower()
            return name:find("%.jsonl$") or name:find("%.jsonl%.zst$") or name:find("%.json$") or name:find("%.zst$")
        end,
        path = KindleFetchSettings:getDownloadDir(),
        onConfirm = on_chosen,
    })
end

-- read the titles, authors and file types of the torrent library's books from the metadata file at path, in a process
-- of its own as one can be gigabytes, saying how many of its files it knows of, then on_changed()
local function importTitles(library, path, on_changed)
    BackgroundTask.withMessage(
        "importing a torrent's titles",
        _("Reading the titles of the library's books..."),
        function()
            local completed, matched, count = Trapper:dismissableRunInSubprocess(function()
                return TorrentIndex.import(library.info_hash, path)
            end, HttpUtil.getTrapWidget())
            -- (written by the other process)
            TorrentIndex.forget(library.info_hash)
            if not completed then
                return nil, Errors.CANCELLED
            end
            return matched, count
        end,
        function(matched, count)
            if matched == nil and count == Errors.CANCELLED then
                LogUtil.info("importing a torrent's titles was called off")
                return
            elseif not matched then
                NotifyUtil.error(T(_("The titles couldn't be imported: %1"), count or Errors.UNEXPECTED))
                return
            end
            NotifyUtil.info(T(_("%1 of the %2 files of %3 have titles now"), matched, count, library.name))
            if on_changed then
                on_changed()
            end
        end
    )
end

-- change the torrent library's name or the addresses of the computers seeding it, or whether its trackers are used, or
-- read its books' titles from a metadata file (see TorrentIndex), or replace its torrent, as once books have been added
-- to the folder it's of, which makes a torrent of its own; fields are what was typed before, and fields.trackers
-- whether the trackers are to be used
function TorrentSettings.edit(library, on_changed, fields)
    fields = fields or { library.name, table.concat(library.peers, ", "), trackers = library.trackers }
    local dialog
    dialog = MultiInputDialog:new {
        title = T(_("Edit %1"), library.name),
        fields = {
            { text = fields[1], hint = _("Name") },
            { text = fields[2], hint = ADDRESS_HINT },
        },
        buttons = {
            {
                {
                    text = _("Replace the torrent…"),
                    callback = function()
                        dialog:onCloseKeyboard()
                        chooseTorrentFile(function(path)
                            UIManager:close(dialog)
                            replaceTorrent(library, path, on_changed)
                        end)
                    end,
                },
                {
                    text = _("Import titles…"),
                    callback = function()
                        dialog:onCloseKeyboard()
                        chooseMetadataFile(function(path)
                            UIManager:close(dialog)
                            importTitles(library, path, on_changed)
                        end)
                    end,
                },
            },
            {
                {
                    text = trackersText(fields.trackers),
                    callback = function()
                        local typed = dialog:getFields()
                        typed.trackers = not fields.trackers or nil
                        UIManager:close(dialog)
                        TorrentSettings.edit(library, on_changed, typed)
                        if typed.trackers then
                            NotifyUtil.message(TRACKERS_ON)
                        end
                    end,
                },
            },
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local typed = dialog:getFields()
                        local peers = typedPeers(typed[2], fields.trackers)
                        if not peers then
                            NotifyUtil.info(ADDRESS_NEEDED)
                            return
                        end
                        UIManager:close(dialog)
                        local changed = {}
                        for key, value in pairs(library) do
                            changed[key] = value
                        end
                        local name = StringUtil.trim(typed[1])
                        changed.name = name ~= "" and name or library.name
                        changed.peers = peers
                        changed.trackers = fields.trackers or nil
                        local ok, err = Libraries.update(changed)
                        if not ok then
                            NotifyUtil.error(err)
                            return
                        end
                        if on_changed then
                            on_changed()
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return TorrentSettings
