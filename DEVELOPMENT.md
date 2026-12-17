# Developing KindleFetch

These instructions are for Linux.

## Setup

```bash
git clone --recurse-submodules https://github.com/william-spongberg/KindleFetch.koplugin.git
cd KindleFetch.koplugin
```

The `koreader` submodule is KOReader's source. It's used for editor autocompletion (see `.luarc.json`) and for building KOReader yourself. If you cloned without `--recurse-submodules`, run `git submodule update --init`.

The tests and linter need LuaJIT and luarocks. If you don't have them, [hererocks](https://github.com/luarocks/hererocks) installs both into your home folder, and the other tools follow:

```bash
curl -fsSL -o hererocks.py https://raw.githubusercontent.com/luarocks/hererocks/master/hererocks.py
python3 hererocks.py ~/.local/share/hererocks/luajit -j 2.1 -r latest
export PATH="$HOME/.local/share/hererocks/luajit/bin:$PATH"
luarocks install busted
luarocks install luacov
luarocks install luacheck

# StyLua: use this version, as CI checks against it
gh release download --repo JohnnyMorganz/StyLua v2.5.2 --pattern 'stylua-linux-x86_64.zip'
unzip stylua-linux-x86_64.zip -d ~/.local/bin
```

The commands below assume these tools are on your `PATH`.

## Running KindleFetch

### In the KOReader desktop app

Install KOReader from [Flathub](https://flathub.org/apps/rocks.koreader.KOReader), then copy the plugin into its data folder and start it, saving the log to `crash.log`:

```bash
flatpak install flathub rocks.koreader.KOReader
rsync -av --delete kindlefetch.koplugin ~/.var/app/rocks.koreader.KOReader/config/koreader/plugins && flatpak run rocks.koreader.KOReader 2>&1 | tee crash.log
```

Run the `rsync` line again after each change. KindleFetch is under **Search → Kindle Fetch**. For more detail in the log, turn on **Tools → More tools → Developer options → Enable debug logging** and look for `KindleFetch:` lines. On a computer, KOReader skips the plugin and curl update checks.

> Don't also copy it into the Flatpak's own `plugins` folder under `/var/lib/flatpak/…`. KOReader loads a plugin it finds in both places twice. That folder is also replaced whenever KOReader updates.

### In KOReader built from source

To debug KOReader itself, follow its [build instructions](koreader/doc/Building.md), then run it with the plugin linked into a git-ignored data folder:

```bash
cd koreader
./kodev fetch-thirdparty && ./kodev build
mkdir -p ../.dev-home/plugins
ln -sfn ../../kindlefetch.koplugin ../.dev-home/plugins/kindlefetch.koplugin
KO_HOME="$(pwd)/../.dev-home" ./kodev run -s=kindle-paperwhite
```

### On a device

Copy `kindlefetch.koplugin` into KOReader's `plugins` folder (e.g. `/mnt/us/koreader/plugins` on a Kindle) and restart KOReader. The log is in `koreader/crash.log`.

## Testing

### Unit tests

The tests in `spec/` run with [busted](https://lunarmodules.github.io/busted/) on LuaJIT. KOReader's modules are stubbed in `spec/helper.lua`, so you don't need KOReader installed. A few tests use `zip`, `unzip`, `sha256sum` and `md5sum`.

```bash
busted                                        # every test but the live ones
busted --coverage && luacov                   # with a coverage report in luacov.report.out
busted --tags=live                            # only the live ones
```

Tests tagged `#live` use the real sites: mirror lookup on Open Slum and Wikipedia, searching each site, logging in to Z-Library, and the curl build on GitHub. CI leaves them out of every push, so a site being down doesn't fail the build. Instead, the **Live sites** workflow runs them daily to catch site changes. A live test is skipped rather than failed when its site can't be reached.

Z-Library's live tests are skipped unless `KINDLEFETCH_ZLIB_EMAIL` and `KINDLEFETCH_ZLIB_PASSWORD` are set. The workflow takes them from repository secrets of the same names.

The torrent tests use the `.torrent` files in `spec/fixtures/torrents/`, which `make.py` there made with Transmission's `transmission-create` (and itself, for the hybrid and v2-only ones), and talk to `spec/fakepeer.lua`, a peer seeding them with no network. Run `python3 spec/fixtures/torrents/make.py` to make them again, then update the info hashes in `spec/fixtures.lua`.

Tests tagged `#torrent` connect to a real torrent app instead, handshaking, fetching the torrent's details and downloading every file. They're skipped unless the variables below say what to connect to. They reach it through `spec/ffisocket.lua`, as busted's LuaJIT has no luasocket. After running `e2e/run.sh` once, seed its torrent with Transmission and run them:

```bash
transmission-daemon -f -g e2e/.tmp/torrent/config -w e2e/.tmp/torrent/data -P 51499 -O -Y -M &
transmission-remote -a e2e/.tmp/torrent/books.torrent -w e2e/.tmp/torrent/data
KINDLEFETCH_TORRENT_FILE=e2e/.tmp/torrent/books.torrent KINDLEFETCH_TORRENT_PEER=127.0.0.1:51499 \
    KINDLEFETCH_TORRENT_DATA=e2e/.tmp/torrent/data busted --tags=torrent
```

### End-to-end tests

The tests in `e2e/` run KindleFetch in the KOReader Flatpak with no window, tapping through menus and dialogs as a user would. They search each site, download and open *Pride and Prejudice*, manage downloads, change settings and check for updates. They run once per emulated device in `e2e/profiles.lua` (a basic Kindle, Kindle Paperwhite, Kobo Aura One and Android phone), and always use the repository's copy of the plugin.

They need internet access, take a few minutes, and aren't run in CI.

```bash
e2e/run.sh                          # every device
e2e/run.sh -p kindle-paperwhite     # one device
e2e/run.sh -p kindle Downloading    # only tests whose name contains "Downloading"
e2e/run.sh -k koreader/koreader-emulator-x86_64-linux-gnu-debug/koreader   # KOReader built from source
```

- **Z-Library** tests need the same environment variables as above. Only the Kindle Paperwhite downloads from it, as each download counts against the account's daily limit.
- **Library** tests (`e2e/library_e2e.lua`) need Calibre installed (e.g. `sudo dnf install calibre`) and not open. `run.sh` starts Calibre's content server on a test library in `e2e/.tmp/calibre`, with a login, so that Digest authentication is covered.
- **Torrent library** tests (`e2e/torrent_e2e.lua`) need Transmission's `transmission-daemon`, `-create`, `-remote` and `-show` (e.g. `sudo dnf install transmission-daemon transmission-cli`). `run.sh` seeds a torrent of a Calibre-like folder in `e2e/.tmp/torrent` from `127.0.0.1:51499` only, without DHT, local peer discovery or port mapping. The folder also holds the book named by its md5, for importing titles. Where Python is installed, `e2e/tracker.py` is the torrent's tracker, on `127.0.0.1:6979`, giving only that seeder.

Screenshots of each step, downloaded books and KOReader's log go in `e2e/.tmp/<device>/`, along with a screenshot of any failure.

## Formatting and linting

Code is formatted with [StyLua](https://github.com/JohnnyMorganz/StyLua) (`stylua.toml`) and linted with [luacheck](https://github.com/lunarmodules/luacheck) (`.luacheckrc`, based on KOReader's). CI checks both on every push.

```bash
stylua .
luacheck .
```

## CI workflows

| Workflow | When | What |
| --- | --- | --- |
| Tests | Every push and fork PR | Formatting, lint, unit tests (except live ones) and coverage |
| Live sites | Daily | The `#live` tests |
| Site status | Hourly | Runs `.github/site-status.sh` and pushes a Shields badge file per site to the `badges` branch, which the README's status badges read. It can't use Open Slum, which blocks GitHub's servers |
| Release | Manually | See [Releasing](#releasing) |

## Releasing

Run the **Release** workflow from the Actions tab, or:

```bash
gh workflow run release.yml -f bump=minor   # or major / patch
```

It runs the tests, bumps `version.txt`, tags the release, and publishes `kindlefetch.koplugin.zip` with the commits since the last release.

## Code layout

```
kindlefetch.koplugin/
├── main.lua              # Entry point: loads the plugin, falling back to safe mode if it fails to start
├── kindlefetch.lua       # Menus, running searches, downloading and opening books
├── safemode.lua          # Minimal menu shown when the plugin can't start, offering to roll back
├── _meta.lua             # Plugin metadata
├── settings/
│   ├── settings.lua          # Persistent preferences
│   ├── settingspage.lua      # Settings UI and clearing caches
│   ├── savedlibrary.lua      # A saved library: catalogue, search method and login, or torrent and computers
│   └── savedzlibaccount.lua  # The saved Z-Library account: email, user id and key
├── api/
│   ├── site.lua              # Base for every site: paging, caching and explaining failures
│   ├── sites.lua             # The list of sites
│   ├── libgensearch.lua      # Library Genesis: scrapes search results and download links
│   ├── zlibsearch.lua        # Z-Library: its app's API
│   ├── zlibaccount.lua       # Z-Library login and authenticated API requests
│   ├── iasearch.lua          # Internet Archive: its search API
│   ├── gutenbergsearch.lua   # Project Gutenberg: its OPDS catalogue
│   ├── opdssearch.lua        # Your libraries: finding and searching OPDS catalogues
│   ├── torrentsearch.lua     # Your libraries: searching a torrent's files on the device
│   ├── libraries.lua         # Your libraries as sites
│   ├── urlapi.lua            # Looks up Library Genesis mirrors and Z-Library addresses
│   ├── multisearch.lua       # Searches several sites at once, one coroutine each
│   ├── searchsession.lua     # One search: its books, each site's next page and what's shown
│   ├── book.lua              # A found book: display title, file name and size
│   ├── downloader.lua        # Finds download links and downloads, keeping the device awake
│   └── transfer.lua          # One download's lifecycle: link, download, pause, check, done or failed
├── ui/
│   ├── searchbox.lua         # Search box: query, sites and "search in"
│   ├── resultsview.lua       # Results list with filtering and searching again
│   ├── bookmenu.lua          # Menu with covers and pagination
│   ├── bookfilter.lua        # Filters over the results, with counts
│   ├── coverplaceholder.lua  # Placeholder while a cover downloads
│   ├── downloadprompt.lua    # Book details, cover, save location and Download button
│   ├── downloadprogress.lua  # Progress with Hide and Cancel
│   ├── waitingmessage.lua    # "Waiting for…" message with Cancel
│   ├── backgroundtask.lua    # Runs network work without blocking KOReader
│   ├── errorfixes.lua        # The fix buttons offered with errors
│   ├── zliblogin.lua         # Z-Library login dialog
│   ├── librarysettings.lua   # Adding, editing and removing libraries
│   ├── torrentsettings.lua   # Adding and editing torrent libraries
│   └── diagnostics.lua       # Diagnostics report and connection test
├── cache/
│   ├── cache.lua             # Generic cache with expiry and size limits
│   ├── searchcache.lua       # Search results (14 days, 100 entries)
│   ├── urlcache.lua          # Mirror addresses (7 days)
│   └── covercache.lua        # Covers on disk (500 entries)
├── updater/
│   ├── pluginupdater.lua     # Updates from GitHub releases
│   ├── curlupdater.lua       # Installs static curl 8.21.0 on Kindles
│   └── rollback.lua          # Keeps the previous version to roll back to
└── util/
    ├── httputil.lua          # Fetches pages and files, picking a transport
    ├── curltransport.lua     # Transport: curl in the background
    ├── koreadertransport.lua # Transport: KOReader's own HTTP
    ├── request.lua           # Per-host request options: proxy, DNS, login, timeouts
    ├── httpdownload.lua      # Downloads with KOReader's HTTP in a child process
    ├── httplogin.lua         # Basic and Digest login for KOReader's HTTP
    ├── librarysites.lua      # Library logins, sent only to their own host and never logged
    ├── opdsfeed.lua          # OPDS feed parsing
    ├── bencode.lua           # Bencode, the format of torrents
    ├── torrentmeta.lua       # Torrents' metainfo: files, pieces and which pieces hold each file
    ├── magnet.lua            # Magnet links
    ├── torrentfiles.lua      # Libraries' .torrent files, kept in the settings folder
    ├── peerwire.lua          # BitTorrent's messages, as bytes and back
    ├── peerconnection.lua    # A connection to a peer: handshake, messages and what it has
    ├── torrentdownload.lua   # Downloads a torrent's file from its peers in a child process
    ├── torrenttransport.lua  # Transport: BitTorrent, for torrent libraries
    ├── torrentmetadata.lua   # Fetches a magnet link's torrent from a peer (BEP 9 and 10)
    ├── tracker.lua           # Asks a torrent's trackers for peers, over HTTP and UDP (BEP 3, 15 and 23)
    ├── torrentindex.lua      # A torrent's titles, imported from metadata such as Anna's Archive's
    ├── zstdlines.lua         # Reads a file's lines, decompressing zstd as it goes
    ├── curlutil.lua          # Builds curl commands and explains exit codes
    ├── curlversion.lua       # Detects curl's version and features
    ├── backgroundprocess.lua # Tracks background processes
    ├── proxyutil.lua         # KOReader's HTTP proxy setting
    ├── shellutil.lua         # Shell quoting and update install steps
    ├── filecheck.lua         # Identifies downloaded files and checks MD5s
    ├── fileutil.lua          # File and folder operations
    ├── pathutil.lua          # Plugin and temp folder paths
    ├── errors.lua            # Error types and their fixes
    ├── guard.lua             # Catches errors in scheduled callbacks and cleans up
    ├── languagecodes.lua     # Language code mapping
    ├── stringutil.lua        # String helpers
    ├── versionutil.lua       # Version comparison
    ├── logutil.lua           # Logger wrapper
    └── notifyutil.lua        # Notifications and persistent error messages
```

## How it works

### Networking

- Pages and files are fetched with **curl** in the background where it's available and can connect securely, so KOReader stays responsive and searches can be cancelled. Otherwise KindleFetch falls back to **KOReader's own HTTP**, which blocks KOReader until each request finishes, so sites are then searched one after another.
- Everything goes through KOReader's HTTP proxy when it's set. Proxy settings, forms, cookies and logins are passed to curl in a file, never on its command line.
- Hosts on the local network (e.g. `192.168.1.10` or `nas.local`) skip the proxy and encrypted DNS, and time out after 5 seconds.

### Mirrors

- Library Genesis mirrors and Z-Library addresses are looked up on [Open Slum](https://open-slum.org), then Wikipedia, then the last known list, then the list built into the release. Mirrors Open Slum reports as down are tried last.
- Only plain host names are accepted, as Wikipedia can be edited by anyone. Z-Library addresses must match known Z-Library domains, since your password is sent to them.
- The last mirror that worked is tried first. A mirror that doesn't answer is moved to the back for an hour. One that answers with something other than Library Genesis is dropped. A mirror that connects but sends nothing for 20 seconds is abandoned.
- If Library Genesis' shared database is overloaded, every mirror reports it at once, so KindleFetch says so rather than looking mirrors up again.
- The search message and download progress show which mirror is being tried and why the previous one failed.

### Searching

- Ticked sites are searched in parallel with `MultiSearch`, one coroutine each. Results are shown as each site answers, and results are cached per query, page and preferences.
- **Library Genesis** has no language or file type filter and returns 25 results a page, so KindleFetch reads up to 5 pages at a time until it has at least 10 matching books.
- **Z-Library** uses its app's API, 50 books per page, filtered by language and file type on the server.
- **Internet Archive** uses its search API for downloadable books in the preferred languages and formats, most downloaded first, 50 per page.
- **Project Gutenberg** uses its OPDS search, 25 per page. When more than one language is chosen, it filters by the language tag the catalogue adds to non-English titles.
- **Your libraries** use their OPDS search link or OpenSearch description, found when the library is added. Calibre is searched with its own query syntax, filtered on the server, and a 404 means no results. These searches aren't cached.
- Filtering in the results (`BookFilter`) is a hide-list rather than a show-list, so books arriving later with new values still appear.

### Covers

Covers for the visible page download in parallel with curl's `--parallel`, with one connection per cover, as Library Genesis won't share them. The next page's covers are prefetched. Each cover appears as it arrives, at most once a second. A cover that stalls for 10 seconds, or isn't an image, is dropped.

### Downloading

1. The destination folder is checked first: it must exist and be writable, and no other download may be writing to the same name. If the configured folder is missing (e.g. an SD card was removed), the default folder is used instead.
2. The download link is resolved:
   - **Library Genesis**: the mirror's ads page, found by the book's MD5.
   - **Z-Library**: the API, after checking the daily limit. Links point to random servers, so a failing one is retried with a fresh link, which doesn't count again.
   - **Internet Archive**: the best file for the format, e.g. a text PDF over an image-only one.
   - **Your libraries**: the catalogue's link, logging in where needed. A torrent library's is `torrent:<info hash>/<file>`, which its own transport downloads (see Torrents).
3. The file downloads to a `.part` file next to its destination, so half a book never appears in your library. Progress comes from the response headers and updates every 0.5 seconds, reporting a stall after 10 seconds without data. After 30 seconds without data, the download resumes from where it stopped, up to two more times.
4. While downloading, standby, AutoSuspend and the Kindle screensaver are held off. If Wi-Fi drops anyway, the download pauses and resumes with the same link.
5. The finished file is checked against its expected type (catching HTML error pages), its size, and its MD5 where the site gives one (Library Genesis and Internet Archive). Z-Library downloads that fail the check are retried with a new link.
6. The `.part` file is renamed into place.

Downloads are cancelled when KOReader closes, including when USB storage is shared, so curl doesn't keep writing to storage the computer is using.

### Torrents

A torrent library is a torrent the user seeds from their own computer, or a public one where its trackers are used. Its `.torrent` file is kept in the settings folder (`kindlefetch/torrents/`), and its files are searched on the device, so nothing is sent to search it.

- `Site:transport()` says how a site's books download. Other sites use curl or KOReader's HTTP. A torrent library uses `TorrentTransport`, whose `TorrentDownload` runs in a child process and leaves what curl would: the book's bytes in the `.part` file, a headers file with its size, and an exit code. `Transfer` therefore follows it as it does any download, including pausing when Wi-Fi drops and carrying on from the `.part` file. `Site:explainDownloadFailure` turns its exit codes into errors with their fixes.
- The download connects to up to 5 peers at once, without blocking, through `socket.select`. With each, it swaps handshakes, says it's interested and waits to be unchoked. Torrent apps unchoke in turns, Transmission every 10 seconds. It then asks each peer for 16 KiB blocks of the pieces it has, 8 at a time, running on into the next pieces. Only the piece being waited on and a few blocks after it are held in memory. Each piece is checked against its SHA-1, and asked for again up to 3 times if it doesn't match. A peer that sends 2 bad pieces is dropped where others are sending. The book's bytes in each piece are appended to the `.part` file. A dropped connection is made again up to 3 times.
- It only ever downloads: it never says it has pieces, and never answers requests. It only connects to the addresses the user entered, with no trackers, DHT or peer exchange, unless the library uses the torrent's trackers.
- With trackers on, `Tracker` asks them one at a time for peers, once the addresses entered have failed (or there are none). It only asks while no peer is part of the way through connecting, as a dead tracker can take 10 seconds, and their time would run out. Up to 10 peers can be connecting at once, as most of a public torrent's can't be reached. A peer a tracker gave has 2 minutes to unchoke, as a busy one only sends to a peer that never uploads in turns (optimistic unchoking, every 30 seconds). A magnet link's `tr` trackers are saved in its `.torrent` file, and asked for peers to fetch its details from.
- `TorrentIndex` reads a metadata file of JSON lines into `kindlefetch/torrents/<info hash>.index`, which `TorrentSearch` names the books by. A file's AACID matches its own record, and its primary id the records of its collection (`zlib3_files` to `zlib3_records`). A file named by its md5 matches the records with that md5. Each line is matched with patterns, and only read as JSON where it matches, as Anna's Archive's metadata has millions of lines. `ZstdLines` decompresses `.zst` files a piece at a time, as KOReader's `ffi/zstd` only does whole files.
- A magnet link has only the info hash, so `TorrentMetadata` fetches the info dictionary from the computer with the extension protocol (BEP 10) and `ut_metadata` (BEP 9). It checks the dictionary against the info hash, and saves it as a `.torrent` file.
- Torrent apps close the connection, without saying why, to a peer asking for a torrent they aren't seeding. This is taken to mean the torrent isn't seeded.
- v1 and hybrid torrents are read, including the pad files of BEP 47. v2-only torrents are turned down, as are pieces over 16 MiB, since each piece is held whole until it's checked.

### Library logins

A library's login is only sent to its own host, and never logged or placed in a URL. curl handles Basic and Digest authentication itself. KOReader's HTTP only supports Basic, so `httplogin.lua` implements Digest (as Calibre uses without HTTPS) and follows redirects manually so the login isn't forwarded elsewhere. A library whose HTTPS certificate curl rejects isn't retried with KOReader's HTTP.

### Updates

- At most once a day while connected (or from **Check for updates**), the latest release is fetched from GitHub in the background. Without a usable curl, this only happens on a manual check, as KOReader's HTTP would block it.
- Plugin updates show release notes, unzip next to the plugin, and keep the previous version for **Go back to v…**. If a new version can't start, safe mode offers to roll back.
- On Kindles with curl older than 8.21.0, KindleFetch offers a static build. It downloads it with KOReader's HTTP, verifies it is the released build and that it runs, then replaces the old one.
- A declined update is only offered again on a manual check.

### Errors

- Errors with a known fix offer it as a button (Log in, Update curl, Use encrypted DNS, Turn on Wi-Fi, Try again), and offer other sites when a search fails or finds nothing.
- curl exit codes are translated into readable messages, which stay on screen until dismissed.
- `guard.lua` wraps callbacks KOReader runs later, so a bug logs its location to `crash.log` and cleans up instead of crashing KOReader.
