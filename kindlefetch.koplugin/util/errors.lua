local T = require("ffi/util").template
local _ = require("gettext")

-- what went wrong where the code told acts on it, not just says it: compared by value, and said one way everywhere
local Errors = {}

-- what fixes each error, by kind (see ErrorFixes), where something does, and which errors these are
local fixes, known = {}, {}

-- an error called name, said as message, which fix fixes where given
local function define(name, message, fix)
    Errors[name] = message
    fixes[message] = fix
    known[message] = name
end

-- have fix (see ErrorFixes) fix what's said as message, where that isn't one of these
function Errors.setFix(message, fix)
    fixes[message] = fix
end

-- called off with a Cancel button, which isn't said, as it was asked for
define("CANCELLED", _("request cancelled"))
-- curl, or the shell that runs it, couldn't be started, which isn't the same as being called off
define("START_FAILED", _("could not start curl"))
-- a mistake in Kindle Fetch itself, logged with where it happened (see Guard)
define("UNEXPECTED", _("something went wrong, see crash.log"), "report")
-- neither the mirrors nor the pages listing them answered at all, as when the device isn't connected to the internet
define("NO_CONNECTION", _("no internet connection"), "connect")
-- none of the sites searched could be found, as where there's none, or where the network's DNS doesn't have them (#55)
define("SITES_UNFOUND", _("no internet connection, or this network is blocking the sites"), "encrypted_dns")
-- another site answered for the one asked, as a hotel's Wi-Fi does until it's logged into (see UrlApi.isAnotherSites)
define(
    "WIFI_LOGIN",
    _("another page came instead of the site's, so the Wi-Fi may need logging into first, in a web browser")
)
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
-- an update or a login that wasn't sent, as KOReader's HTTP can't check the site is the one it says (see KoreaderHttp)
define(
    "UNCHECKED",
    _("this KOReader is too old to check that the site is the real one. Update KOReader, then try again")
)
-- or on a Kindle, whose curl can be updated instead
define(
    "UNCHECKED_CURL",
    _(
        "this KOReader is too old to check that the site is the real one. Update curl from "
            .. "Search → Kindle Fetch → Check for updates, or update KOReader"
    ),
    "update_curl"
)
-- nor can it keep one from the HTTP proxy it goes through
define(
    "UNSAFE_PROXY",
    _(
        "without an up-to-date curl, the HTTP proxy could read and change this. Turn the proxy off in Kindle Fetch's "
            .. "settings, then try again"
    ),
    "proxy"
)
-- Library Genesis' DDoS protection answered in place of its mirrors
define("BLOCKED", _("Library Genesis is blocking automated searches right now, try again later"))
-- Library Genesis' database is refusing connections, as it does while it's very busy
define("BUSY", _("Library Genesis is too busy to send books right now, try again in a few minutes"))
define("BUSY_SEARCH", _("Library Genesis is too busy to search right now, try again in a few minutes"))
define("BLOCKED_DOWNLOAD", _("Library Genesis is blocking automated downloads right now, try again later"))
-- Library Genesis leaves out words that are very short or common, and there were no others
define(
    "QUERY_TOO_SHORT",
    _(
        "Library Genesis can't search for words this short or common on their own, so add a longer one, e.g. the "
            .. "author's surname"
    ),
    "nothing"
)
-- nothing on a site's page of results could be read, as when it has changed how its pages are laid out
define(
    "UNREADABLE",
    _("the site's results couldn't be read, as its pages may have changed, so check for updates to Kindle Fetch"),
    "check_updates"
)
-- a site has none of the file types chosen in the settings, so nothing can be found on it
define("NO_FILE_TYPES", _("none of the file types chosen in the settings"))
-- what was found is a recording of a book being read, which isn't in any file type
define("AUDIOBOOK", _("it's an audiobook, which Kindle Fetch can't download"), "nothing")
-- what was found holds several books, e.g. volumes, so which to download is asked (see BookChooser)
define("SEVERAL_BOOKS", _("there are several books in this one, so choose which to download"))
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
define(
    "LIBRARY_NEEDS_LOGIN",
    _("the library needs a username and password, so enter them in Kindle Fetch's settings"),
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
-- a library's next page of results, which was linked to from where the library was before
define("LIBRARY_CHANGED", _("the library has changed since, so search again"), "nothing")
-- a library, e.g. Kavita, Komga or COPS, answers a search with what's to be opened to get to its books, not with them
define(
    "LIBRARY_SERIES",
    _("this library only lists series or categories, which Kindle Fetch can't open to find their books"),
    "nothing"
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

-- whether err may be that the connection failed: all that say so, and those that aren't here, as a site's own words are
local CONNECTION_ERRORS = {
    NO_CONNECTION = true,
    SITES_UNFOUND = true,
    WIFI_LOGIN = true,
    ZLIB_UNFOUND = true,
    UNFOUND = true,
    LIBRARY_UNREACHABLE = true,
}
function Errors.maybeConnection(err)
    return known[err] == nil or CONNECTION_ERRORS[known[err]] == true
end

-- why an answer couldn't be written down, as curl says it, or a download noted (see Transfer)
Errors.STORAGE_FULL = _("KOReader's own storage is full, so make some room on it")

-- what's said where nothing answered, with why it didn't, which is known from then on (see isNoAnswer and causeOf), and
-- fixed as that is
local unanswered = {}
local function sayUnanswered(message, err)
    unanswered[message] = err or "unknown"
    fixes[message] = fixes[err]
    return message
end

-- that the site called name didn't answer, as err
function Errors.noAnswer(name, err)
    -- (it did, but there was no room for it)
    if err == Errors.STORAGE_FULL then
        return err
    end
    return sayUnanswered(T(_("%1 didn't answer (%2)"), name, err), err)
end

-- message, which says that nothing answered, as err
function Errors.unansweredAs(message, err)
    return sayUnanswered(message, err)
end

-- that none of the sites did, each as err
function Errors.noneAnswered(err)
    return sayUnanswered(T(_("none of the sites answered (%1)"), err), err)
end

-- why a site didn't answer, going by what's said of it, or nil where it did
function Errors.causeOf(err)
    return unanswered[err]
end

-- whether err is that nothing answered, which it wouldn't either where there's no connection
function Errors.isNoAnswer(err)
    return unanswered[err] ~= nil or known[err] ~= "WIFI_LOGIN" and CONNECTION_ERRORS[known[err]] == true
end

-- whether err is that something wasn't sent, as it couldn't be sent safely
function Errors.isRefusal(err)
    return err == Errors.UNCHECKED or err == Errors.UNCHECKED_CURL or err == Errors.UNSAFE_PROXY
end

return Errors
