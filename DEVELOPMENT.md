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

Run the `rsync` line again after each change. KindleFetch is under **Search → Kindle Fetch**. For more detail in the log, turn on **Tools → More tools → Developer options → Enable debug logging** and look for `KindleFetch:` lines. On a computer, KindleFetch skips its plugin and curl update checks, and says so when asked to check.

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
busted --exclude-tags=live                          # every test but the live ones
busted --exclude-tags=live --coverage && luacov     # the same, with a coverage report in luacov.report.out
busted --tags=live                                  # only the live ones
```

Tests tagged `#live` use the real sites: mirror lookup on Open Slum and Wikipedia, searching each site, logging in to Z-Library, and the curl build on GitHub. CI leaves them out of every push, so a site being down doesn't fail the build. Instead, the **Live sites** workflow runs them daily to catch site changes. A live test is skipped rather than failed when its site can't be reached.

Z-Library's live tests are skipped unless `KINDLEFETCH_ZLIB_EMAIL` and `KINDLEFETCH_ZLIB_PASSWORD` are set. The workflow takes them from repository secrets of the same names.

The feedback Worker's tests need Node: `node --test "feedback-worker/*.test.js"`

### End-to-end tests

The tests in `e2e/` run KindleFetch in the KOReader Flatpak with no window, tapping through menus and dialogs as a user would. They search each site, download and open *Pride and Prejudice*, manage downloads, change settings and check for updates. They run once per emulated device in `e2e/profiles.lua` (a basic Kindle, Kindle Paperwhite, Kobo Aura One and Android phone), and always use a copy of the repository's plugin, made as they start, as some install other versions over it.

They need internet access, take a few minutes, and aren't run in CI. The Flatpak can't see `/tmp`, so run them from a copy in your home folder.

```bash
e2e/run.sh                          # every device
e2e/run.sh -p kindle-paperwhite     # one device
e2e/run.sh -p kindle Downloading    # only tests whose name contains "Downloading"
e2e/run.sh -k koreader/koreader-emulator-x86_64-linux-gnu-debug/koreader   # KOReader built from source
```

- **Z-Library** tests need the same environment variables as above. Only the Kindle Paperwhite downloads from it, as each download counts against the account's daily limit.
- **Offline** tests (`e2e/offline_*_e2e.lua`) need Python 3 and OpenSSL, but no internet. `run.sh` starts `e2e/standin.py`, which curl and KOReader's HTTP then ask instead of the real sites, and each test says what every address answers with `StandIn.serve` (`e2e/standin.lua`), such as an error, half a book or nothing. Run only these with `e2e/run.sh -p kindle "Offline"`. Those that update or damage KindleFetch start a KOReader of their own, whose logs and screenshots go in a folder named after the test.
- **Library** tests (`e2e/library_e2e.lua`) need Calibre installed (e.g. `sudo dnf install calibre`) and not open. `run.sh` starts Calibre's content server on a test library in `e2e/.tmp/calibre`, with a login, so that Digest authentication is covered.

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
| Tests | Every push and fork PR | Formatting, lint, unit tests (except live ones) and coverage, and the feedback Worker's tests |
| Live sites | Daily | The `#live` tests |
| Site status | Hourly | Runs `.github/site-status.sh` and pushes a Shields badge file per site to the `badges` branch, which the README's status badges read. It can't use Open Slum, which blocks GitHub's servers |
| Release | Manually | See [Releasing](#releasing) |

## Releasing

Run the **Release** workflow from the Actions tab, or:

```bash
gh workflow run release.yml -f bump=minor -f summary="What's new, in a few plain lines"   # or major / patch
```

It runs the tests, bumps `version.txt`, tags the release, and publishes `kindlefetch.koplugin.zip`. The update prompt shows the release's notes, so they're only the summary and a link to the commits since the last release.

## Code layout

```
kindlefetch.koplugin/
├── main.lua              # Entry point: loads the plugin, falling back to safe mode if it fails to start
├── kindlefetch.lua       # Menus, running searches, downloading and opening books
├── safemode.lua          # Minimal menu shown when the plugin can't start, offering other versions, or the latest if the updater is broken too
├── _meta.lua             # Plugin metadata
├── settings/
│   ├── settings.lua          # Persistent preferences
│   ├── settingspage.lua      # Settings UI and clearing caches
│   ├── savedlibrary.lua      # A saved library: catalogue, search method and login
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
│   ├── libraries.lua         # Your libraries as sites
│   ├── urlapi.lua            # Looks up Library Genesis mirrors and Z-Library addresses
│   ├── multisearch.lua       # Searches several sites at once, one coroutine each
│   ├── searchsession.lua     # One search: its books, each site's next page and what's shown
│   ├── book.lua              # A found book: display title, file name and size
│   ├── downloader.lua        # Finds download links and downloads, keeping the device awake
│   └── transfer.lua          # One download's lifecycle: link, download, pause, check, done or failed
├── ui/
│   ├── searchbox.lua         # Search box: query and sites
│   ├── resultsview.lua       # Results list with filtering and searching again
│   ├── bookmenu.lua          # Menu with covers and pagination
│   ├── bookfilter.lua        # Filters over the results, with counts
│   ├── bookchooser.lua       # Choosing one of several books in one
│   ├── fullscreenmenu.lua    # What the settings, lists and results have in common
│   ├── coverplaceholder.lua  # Placeholder while a cover downloads
│   ├── downloadprompt.lua    # Book details, cover and save location, to download or read it
│   ├── downloadprogress.lua  # Progress with Hide and Cancel
│   ├── downloadlist.lua      # Downloads in progress, finished and failed, updated while open
│   ├── waitingmessage.lua    # "Waiting for…" message with Cancel
│   ├── dialogs.lua           # Forms, questions and lists of buttons, as several places show them
│   ├── backgroundtask.lua    # Runs network work without blocking KOReader
│   ├── errorfixes.lua        # The fix buttons offered with errors
│   ├── connection.lua        # Turns Wi-Fi on for what needs it
│   ├── screensize.lua        # Lays dialogs out again when the screen turns
│   ├── secondtap.lua         # Ignores a second tap on what closes something
│   ├── partlybold.lua        # Text with part of it in bold
│   ├── zliblogin.lua         # Z-Library login dialog
│   ├── librarysettings.lua   # Adding, editing and removing libraries
│   ├── diagnostics.lua       # Diagnostics report and connection test
│   └── feedback.lua          # Reports problems and suggests features, as GitHub issues
├── cache/
│   ├── cache.lua             # Generic cache with expiry and size limits
│   ├── searchcache.lua       # Search results (14 days, 100 entries)
│   ├── urlcache.lua          # Mirror addresses (7 days)
│   └── covercache.lua        # Covers on disk (500 entries)
├── updater/
│   ├── installedversion.lua  # The version installed, and the one running until KOReader restarts
│   ├── pluginupdater.lua     # Updates from GitHub releases, or installs any of them
│   ├── rescue.lua            # Installs the latest release from safe mode, using only KOReader's modules
│   └── curlupdater.lua       # Installs static curl 8.21.0 on Kindles
└── util/
    ├── httputil.lua          # Fetches pages and files, picking a transport
    ├── curltransport.lua     # Transport: curl in the background
    ├── koreadertransport.lua # Transport: KOReader's own HTTP
    ├── koreaderhttp.lua      # KOReader's HTTP, checking certificates where it matters
    ├── request.lua           # Per-host request options: proxy, DNS, login, timeouts
    ├── httpdownload.lua      # Downloads with KOReader's HTTP in a child process
    ├── httplogin.lua         # Basic and Digest login for KOReader's HTTP
    ├── librarysites.lua      # Library logins, sent only to their site and the one it's searched at
    ├── opdsfeed.lua          # OPDS feed parsing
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
    ├── listutil.lua          # List helpers
    ├── versionutil.lua       # Version comparison
    ├── logutil.lua           # Logger wrapper
    └── notifyutil.lua        # Notifications and persistent error messages
```

## How it works

### Networking

- Pages and files are fetched with **curl** in the background where it's available and can connect securely, so KOReader stays responsive and searches can be cancelled. Otherwise KindleFetch falls back to **KOReader's own HTTP**, which blocks KOReader until each request finishes, so sites are then searched one after another, with no **Cancel**. A curl that crashes or can't read its certificates is given up on at once. Pages over 10 MB are refused.
- KOReader's HTTP doesn't check certificates itself, so `koreaderhttp.lua` has it check them, and the host name, for GitHub and for anything that sends a login, on every redirect. Where it can't (no certificate bundle, as before KOReader v2026.07, or through an HTTP proxy), the request is refused. A certificate curl rejects only counts towards giving up on curl if KOReader's HTTP accepts it.
- Everything goes through KOReader's HTTP proxy when it's set. Proxy settings, forms, cookies and logins are passed to curl in a file, never on its command line. If that file can't be written, the request fails rather than going without.
- Hosts on the local network (e.g. `192.168.1.10` or `nas.local`) skip the proxy and encrypted DNS, and time out after 5 seconds.

### Mirrors

- Library Genesis mirrors and Z-Library addresses are looked up on [Open Slum](https://open-slum.org), then Wikipedia, then the last known list, then the list built into the release. Mirrors Open Slum reports as down are tried last.
- Only plain host names are accepted, as Wikipedia can be edited by anyone. As your password is sent to Z-Library's addresses, those from Wikipedia must have exactly one of its names (z-lib, z-library, 1lib or singlelogin, with any ending) and are tried after the built-in ones, and those from Open Slum with one of its names are tried first. A redirect is only followed to another of the addresses found.
- The last mirror that worked is tried first. A mirror that doesn't answer, or whose file fails to download, is moved to the back for an hour. One that answers with something other than Library Genesis is dropped. A mirror that connects but sends nothing for 20 seconds is abandoned.
- If Library Genesis' shared database is overloaded, every mirror reports it at once, so KindleFetch says so rather than looking mirrors up again.
- If nothing answers when three mirrors' names in a row are looked up, the network's DNS is down, so the others aren't tried and encrypted DNS is offered.
- When another site answers instead (a redirect elsewhere, or a page asking for something that doesn't name the site), KindleFetch says the Wi-Fi may need logging into.
- The search message and download progress show which mirror is being tried and why the previous one failed.

### Searching

- Ticked sites are searched in parallel with `MultiSearch`, one coroutine each. Results are shown as each site answers, and results are cached per query, page and preferences. Offline, the sites with saved results show them, and the rest are listed as not searched. The saved searches are written to disk once, 10 seconds after the last site answers, or when KOReader saves its settings.
- **Library Genesis** has no language or file type filter and returns 25 results a page, so KindleFetch reads up to 5 pages at a time until it has at least 10 matching books. Fiction includes the separate Russian fiction section.
- **Z-Library** uses its app's API, 50 books per page, filtered by language and file type on the server.
- **Internet Archive** uses its search API for downloadable books in the preferred languages and formats, most downloaded first, 50 per page. Its searches can be 2047 characters long, so with many languages chosen, they are left out and the results filtered instead. Quotation marks are left out too, as it answers them with an error.
- **Project Gutenberg** uses its OPDS search, 25 per page. When more than one language is chosen, it filters by the language tag the catalogue adds to non-English titles, including languages the settings don't offer. Audiobooks are recognised by their icon and left out.
- **Your libraries** use their OPDS search link or OpenSearch description, found when the library is added. Calibre is searched with its own query syntax, filtered on the server, and a 404 means no results. These searches aren't cached. Libraries whose searches only list series (Kavita, Komga, COPS) say so.
- Filtering in the results (`BookFilter`) is a hide-list, so books arriving later with new values still appear, unless half or more of the values are unticked (all but one decade, say): then only those ticked are shown.

### Covers

Covers for the visible page download in parallel with curl's `--parallel`, with one connection per cover, as Library Genesis won't share them. The next page's covers are prefetched. Each cover appears as it arrives, at most once a second. A cover that stalls for 10 seconds, or isn't an image, is dropped. A library with a login is asked for one cover first, and for no more for 10 minutes if it refuses, as Calibre can lock a device out after several failed logins.

### Downloading

1. The destination folder is checked first: it must exist, be writable and have room, and no other download may be writing to the same name, whatever its capitals, as SD cards don't tell them apart. Where KOReader is set to ignore Wi-Fi being off, the download shows that it's waiting for it. If the configured folder is missing (e.g. an SD card was removed), the default folder is used instead, which the prompt and settings say.
2. The download link is resolved:
   - **Library Genesis**: the mirror's ads page, found by the book's MD5.
   - **Z-Library**: the API, after checking the daily limit. Links point to random servers, so a failing one is retried with a fresh link, which doesn't count again.
   - **Internet Archive**: the best file for the format, e.g. a text PDF over an image-only one. Where there are several books in that format, it asks which.
   - **Project Gutenberg**: the best file in the book's catalogue entry, or for TXT, which that doesn't list, `/ebooks/<id>.txt.utf-8`.
   - **Your libraries**: the catalogue's link, logging in where needed.
3. The file downloads to a `.part` file next to its destination, so half a book never appears in your library. Its path is noted in `settings/tmp`, so one left by a crash is removed at the next start. The download stops if its folder goes, e.g. with the SD card. Progress comes from the response headers and updates every 0.5 seconds, reporting a stall after 10 seconds without data. After 30 seconds without data, or when the connection drops, the download resumes from where it stopped, up to two more times. Where the site can't be reached at all, or a login page answers instead, it keeps trying for about two and a half minutes. A site that only answers that it's busy is given up on after 30 seconds. Once the site says how big the book is, the download stops if there isn't room for it along with the others.
4. While downloading, standby, AutoSuspend and the Kindle screensaver are held off. If Wi-Fi drops anyway, the download pauses and resumes with the same link, and the device can sleep while every download is paused.
5. The finished file is checked against its expected type (catching HTML error pages), its size, whether it stops partway (by the end of a ZIP, or of a PDF whose size isn't given), and its MD5 where the site gives one (Library Genesis and Internet Archive). Z-Library downloads that fail the check are retried with a new link.
6. The `.part` file is renamed into place, or to "Title (2)" if a file with its name appeared meanwhile.
7. A download that finishes or fails while hidden only says so in a notification, so it doesn't take a tap meant for something else, and nothing while **Downloads** is open. Why any download failed is in **Downloads**, with **Try again**.

Downloads are cancelled when KOReader closes, including when USB storage is shared from a book or the file browser, so curl doesn't keep writing to storage the computer is using.

### Library logins

A library's login is only sent to its own host and the one its catalogue names for searching (usually the same), and never logged or placed in a URL. A library added at an `http://` address that redirects to HTTPS on the same host is saved at its HTTPS address. Where several libraries share a host, the one whose address shares the most folders with the URL gives the login. curl handles Basic and Digest authentication itself. KOReader's HTTP only supports Basic, so `httplogin.lua` implements Digest (as Calibre uses without HTTPS) and follows redirects manually so the login isn't forwarded elsewhere. A library whose HTTPS certificate is rejected isn't asked again without checking it.

### Updates

- At most once a day while connected (or from **Check for updates**), the latest release is fetched from GitHub in the background. Without a usable curl, this only happens on a manual check, as KOReader's HTTP would block it.
- Plugin updates show the release's summary (older releases listed every commit after theirs, which is left out), download in the background with a **Cancel**, and unzip next to the plugin. They're written out to storage before replacing the installed version, which is put back if that fails. A zip with links in it is refused. The offer to restart afterwards says how many downloads that would stop, and is repeated on a manual check until KOReader has restarted.
- **Choose Version** lists the releases on GitHub, without prereleases, those missing the zip, or versions that aren't just numbers. Installing one turns automatic checks off, so it isn't offered an update. Versions before v0.4 aren't listed: v0.3 offers updates regardless, and v0.1 and v0.2 can't update. If Kindle Fetch can't start, safe mode offers the same list. If the updater can't load either, safe mode offers to install the latest release, checking GitHub's certificate at each redirect.
- On Kindles with curl older than 8.21.0, KindleFetch offers a static build. It downloads it with KOReader's HTTP (without checking the certificate, as the file's hash is known), verifies it is the released build and that it runs, then replaces the old one.
- **Skip this version** only offers it again on a manual check. Closing the offer to update leaves it for the next day.

### Errors

- Errors with a known fix offer it as a button (Log in, Update curl, Use encrypted DNS, Turn on Wi-Fi, Try again), and a search that fails or finds nothing offers **Choose sites…**, to search again on others.
- curl exit codes are translated into readable messages, which stay on screen until dismissed.
- `guard.lua` wraps callbacks KOReader runs later, so a bug logs its location to `crash.log` and cleans up instead of crashing KOReader.

### Feedback

**Send feedback** posts to a Cloudflare Worker (`feedback-worker/`), as GitHub only takes issues from accounts and a token in the plugin could be copied by anyone. The Worker files each report as an issue, as a GitHub App's bot that can only write issues.

- It takes 3 reports from an address in 24 hours (an IPv6 network counts as one address), and 50 from everyone. Addresses are only kept hashed, and are deleted within a day of the last report. A report sent again, as its answer was lost, is only filed once.
- Links, mentions and formatting in a report are made plain text.
- The names of books and searches are left out of the errors sent, going by the quotes they're logged in, so log them with `%q`.

To set it up, run `node feedback-worker/setup.mjs` and approve the pages it opens, then set `Feedback.URL` to the address it gives. After changing the Worker, run `npx wrangler@4 deploy` in its folder. To stop taking feedback, suspend the app in GitHub's settings.
