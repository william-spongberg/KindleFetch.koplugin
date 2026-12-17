local _ = require("gettext")

-- what went wrong where the code told acts on it, not just says it: compared by value, and said one way everywhere
local Errors = {}

-- what fixes each error, by kind (see ErrorFixes), where something does
local fixes = {}

-- an error called name, said as message, which fix fixes where given
local function define(name, message, fix)
    Errors[name] = message
    fixes[message] = fix
end

-- called off with a Cancel button, which isn't said, as it was asked for
define("CANCELLED", _("request cancelled"))
-- curl, or the shell that runs it, couldn't be started, which isn't the same as being called off
define("START_FAILED", _("could not start curl"))
-- a mistake in Kindle Fetch itself, logged with where it happened (see Guard)
define("UNEXPECTED", _("something went wrong, see crash.log"))
-- neither the mirrors nor the pages listing them answered at all, as when the device isn't connected to the internet
define("NO_CONNECTION", _("no internet connection"), "connect")
-- Z-Library no longer accepts the account's key, e.g. once logged out of elsewhere, or there isn't one
define("LOGGED_OUT", _("Z-Library has logged Kindle Fetch out, so log in again"), "log_in")
-- a Kindle's own curl, which is too old to connect to Library Genesis
define(
    "OUTDATED_CURL",
    _(
        "this Kindle's curl is too old to download books. Update it from "
            .. "Search → Kindle Fetch → Check for updates"
    ),
    "update_curl"
)
-- Library Genesis' DDoS protection answered in place of its mirrors
define("BLOCKED", _("Library Genesis is blocking automated searches right now, try again later"))
-- Library Genesis' database is refusing connections, as it does while it's very busy
define("BUSY", _("Library Genesis is too busy to send books right now, try again in a few minutes"))
define("BUSY_SEARCH", _("Library Genesis is too busy to search right now, try again in a few minutes"))
define("BLOCKED_DOWNLOAD", _("Library Genesis is blocking automated downloads right now, try again later"))
-- nothing on a site's page of results could be read, as when it has changed how its pages are laid out
define(
    "UNREADABLE",
    _("the site's results couldn't be read, as its pages may have changed, so check for updates to Kindle " .. "Fetch")
)
-- a site has none of the file types chosen in the settings, so nothing can be found on it
define("NO_FILE_TYPES", _("none of the file types chosen in the settings"))
-- none of Z-Library's addresses' names could be looked up, though their list's could, as for Library Genesis below
define(
    "ZLIB_UNFOUND",
    _(
        "none of Z-Library's addresses can be found on this network, which may be blocking them. Try another Wi-Fi "
            .. "network or DNS server"
    ),
    "encrypted_dns"
)
-- a library the user has added (see Libraries) needs logging in to, or turned down the username and password
define(
    "LIBRARY_LOGIN",
    _("the library didn't accept the username and password, so check them in Kindle Fetch's settings"),
    "libraries"
)
-- Calibre's content server has stopped letting the device log in for a while after too many failures, if set up to
define(
    "LIBRARY_LOCKED_OUT",
    _(
        "the library has stopped letting this device log in for a while, after too many wrong passwords. Wait a few "
            .. "minutes, then try again"
    )
)
-- a library couldn't be connected to at all, as when the device isn't on the network it's on
define(
    "LIBRARY_UNREACHABLE",
    _("the library can't be reached. Check it's running, and that this device is on its network"),
    "try_again"
)
-- a torrent library's computer (see TorrentSearch) couldn't be connected to, as when its torrent app isn't running
define(
    "TORRENT_UNREACHABLE",
    _(
        "your computer didn't answer. Check its torrent app is running, and that its port is allowed through the "
            .. "firewall"
    ),
    "try_again"
)
-- it stopped sending the book, or never started, as when its torrent app has too many peers to send to already
define(
    "TORRENT_STALLED",
    _("your computer stopped sending the book. Check its torrent app is still seeding the torrent, then try again"),
    "try_again"
)
define("TORRENT_DROPPED", _("the connection to your computer dropped"), "try_again")
-- it's seeding another torrent, as once books have been added to the folder, which makes a torrent of its own
define(
    "TORRENT_NOT_SEEDED",
    _(
        "your computer isn't seeding this library's torrent. Start it in its torrent app, or replace the library's "
            .. "torrent with the one it's seeding"
    ),
    "libraries"
)
define(
    "TORRENT_NOT_BITTORRENT",
    _("something other than a torrent app answered at your computer's address, so check its port"),
    "libraries"
)
define(
    "TORRENT_MISSING_PIECE",
    _("your computer doesn't have all of this book yet. Wait for its torrent app to finish downloading it")
)
-- where the torrent's trackers were asked for peers too (see SavedLibrary), so it isn't only the user's computer
define(
    "TORRENT_NO_PEERS",
    _("none of the torrent's peers could be downloaded from. Few may be seeding it, so try again later"),
    "try_again"
)
define(
    "TORRENT_PEERS_BUSY",
    _("the torrent's peers didn't send anything, as they may be busy sending to others. Try again later"),
    "try_again"
)
define("TORRENT_PEERS_DROPPED", _("the connections to the torrent's peers dropped"), "try_again")
define(
    "TORRENT_PEERS_BAD_PIECES",
    _("the book kept arriving damaged from the torrent's peers. Try again later"),
    "try_again"
)
define(
    "TORRENT_NO_SEEDER",
    _("none of the torrent's peers that could be reached has all of this book. Try again later"),
    "try_again"
)
define(
    "TORRENT_BAD_PIECES",
    _("the book kept arriving damaged. Have the torrent app on your computer check the torrent's files")
)
-- none of Library Genesis' mirrors' names could be looked up, though the page listing them could be (#55)
define(
    "UNFOUND",
    _(
        "none of Library Genesis' sites can be found on this network, which may be blocking them. Try "
            .. "another Wi-Fi network or DNS server"
    ),
    "encrypted_dns"
)

-- the kind of fix for err (see ErrorFixes), or nil where nothing fixes it
function Errors.fixOf(err)
    return fixes[err]
end

return Errors
