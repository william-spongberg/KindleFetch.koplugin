# KindleFetch

<a href="https://github.com/william-spongberg/KindleFetch.koplugin"><img src="https://img.shields.io/github/stars/william-spongberg/KindleFetch.koplugin" height="25px" alt="Github star tracker"></a> <a href="https://github.com/william-spongberg/KindleFetch.koplugin"><img src="https://img.shields.io/github/downloads/william-spongberg/KindleFetch.koplugin/total.svg" height="25px" alt="Github downloads tracker"></a> <a href="https://github.com/william-spongberg/KindleFetch.koplugin"><img src="https://img.shields.io/github/v/release/william-spongberg/KindleFetch.koplugin" height="25px" alt="Github release version tracker"></a>

<a href="https://github.com/william-spongberg/KindleFetch.koplugin/actions/workflows/site-status.yml"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Fwilliam-spongberg%2FKindleFetch.koplugin%2Fbadges%2Flibgen.json&cacheSeconds=3600" height="25px" alt="Whether Library Genesis is up"></a> <a href="https://github.com/william-spongberg/KindleFetch.koplugin/actions/workflows/site-status.yml"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Fwilliam-spongberg%2FKindleFetch.koplugin%2Fbadges%2Fzlib.json&cacheSeconds=3600" height="25px" alt="Whether Z-Library is up"></a> <a href="https://github.com/william-spongberg/KindleFetch.koplugin/actions/workflows/site-status.yml"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Fwilliam-spongberg%2FKindleFetch.koplugin%2Fbadges%2Farchive.json&cacheSeconds=3600" height="25px" alt="Whether Internet Archive is up"></a> <a href="https://github.com/william-spongberg/KindleFetch.koplugin/actions/workflows/site-status.yml"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Fwilliam-spongberg%2FKindleFetch.koplugin%2Fbadges%2Fgutenberg.json&cacheSeconds=3600" height="25px" alt="Whether Project Gutenberg is up"></a>

A KOReader plugin for searching and downloading books straight to your Kindle, Kobo or any other e-reader running KOReader. It searches Library Genesis, Z-Library, Internet Archive, Project Gutenberg and your own Calibre or OPDS libraries, all at once.

<a href="https://github.com/william-spongberg/KindleFetch.koplugin/releases/latest/download/kindlefetch.koplugin.zip"><img src="https://img.shields.io/badge/Download_KindleFetch-2ea44f" height="25px" alt="Download KindleFetch"></a>

Want to contribute or see how it works? Read [DEVELOPMENT.md](DEVELOPMENT.md).

## Installation

1. Install the latest **stable** KOReader (nightly builds have been known to cause problems). KindleFetch works on v2023.10 and later, and shows covers in the results from v2024.11.
2. Download `kindlefetch.koplugin.zip` with the button above, or an older version from [Releases](https://github.com/william-spongberg/KindleFetch.koplugin/releases).
3. Unzip it into KOReader's `plugins` folder (e.g. `/mnt/us/koreader/plugins` on a Kindle), so that there is a `plugins/kindlefetch.koplugin/main.lua`, and restart KOReader.

**Kindle Fetch** is then at the top of KOReader's Search menu. You can also bind it to a gesture in KOReader's gesture manager, to search the sites you used last, or only Internet Archive or Z-Library.

<img width="350" alt="Kindle Fetch in KOReader's search menu" src="docs/screenshots/01-search-menu.png" /> <img width="350" alt="Kindle Fetch's menu" src="docs/screenshots/02-kindlefetch-menu.png" />

## Features

- **Search several sites at once**, with each site's results shown as soon as they arrive
- **Your own libraries**: Calibre's content server, Calibre-Web and other OPDS catalogues that list books when searched
- **Filter** by language, file type, site, decade, size and more
- **Search from a book**: find more by its author, or search for highlighted text
- **Background downloads** that survive sleep and lost Wi-Fi, and are checked before they're saved
- **Read now**: open a book as soon as it has downloaded
- **Helpful errors** that offer the fix, such as logging in, turning on Wi-Fi or choosing other sites
- **Works around blocked sites** with mirror lookup, encrypted DNS and proxy support
- **Offline results**: recent searches are cached
- **Works with UI plugins** such as [SimpleUI, Bookshelf, Project: Title and ZenOS](#ui-plugins)
- **[Send feedback](#feedback)** from the menu, without a GitHub account
- **Self-updating**, or stays on any version you choose, and offers a newer curl on Kindles
- **Works without curl** (e.g. on some Kobos), using KOReader's own HTTP. Updating and logging in then need KOReader v2026.07 or later

### UI plugins

KindleFetch works alongside plugins that change how KOReader looks. It has been tested with [SimpleUI](https://github.com/doctorhetfield-cmd/simpleui.koplugin), [Bookshelf](https://github.com/AndyHazz/bookshelf.koplugin), [Project: Title](https://github.com/joshuacant/ProjectTitle), [ZenOS](https://github.com/xZenLabs/zen-os) and [VOS](https://github.com/SeriousHornet/vos.koplugin). ZenOS hides KOReader's Search menu, so add KindleFetch to its Launcher (**Add → Action**) or bind it to a swipe.

<img width="350" alt="Searching from SimpleUI's home screen" src="docs/screenshots/28-with-simpleui.png" /> <img width="350" alt="Searching from Bookshelf's home screen" src="docs/screenshots/29-with-bookshelf.png" /> <img width="350" alt="Searching with Project: Title" src="docs/screenshots/30-with-project-title.png" /> <img width="350" alt="Searching from ZenOS's home screen" src="docs/screenshots/31-with-zenos.png" />

## Usage

### Searching

Type a title, author or keyword, or tap **Recent** for one of your last 10 searches. **Sites** chooses which sites to search (by default all of them, once you've logged in to Z-Library). Tap **Cancel** to stop a search.

<img width="350" alt="Search box" src="docs/screenshots/03-search-dialog.png" /> <img width="350" alt="Message saying it's searching, with a button to cancel" src="docs/screenshots/04-searching.png" />

Results appear as each site answers, labelled with the site they came from. Sites still searching are listed at the end, and so are any that failed: tap one to see why and try again. **Load more** fetches further results.

<img width="350" alt="Search results while covers download" src="docs/screenshots/05-search-results-loading-covers.png" /> <img width="350" alt="Search results with covers" src="docs/screenshots/06-search-results.png" /> <img width="350" alt="Searching Internet Archive and Z-Library at once" src="docs/gifs/searching.gif" />

### Narrowing down results

The menu at the top left of the results hides books without searching again:

- **Sites**, **Languages**, **File types**, **Book types**, **Years** and **Sizes**: untick what to hide. Each list shows how many books have each value, and only appears when the results differ.
- **Downloaded**: hide books you already have, or show only those.
- **Look through the books found**: show only books whose title, author or file type contains some text. Tapping the page number also lets you type some.
- **Show all**: undo every filter.

Books that arrive later, from a slower site or from **Load more**, follow the same filters. A filter that would hide every book is ignored.

To search again instead, the same menu has **Change sites, languages or file types…** and **Search for something else…**, which goes back to the search box.

<img width="350" alt="The results menu" src="docs/screenshots/13-search-results-menu.png" /> <img width="350" alt="The decades the books found are from" src="docs/screenshots/14-search-results-years.png" /> <img width="350" alt="Only the books from the decades ticked" src="docs/screenshots/15-search-results-shown.png" />

### Downloading

1. Tap a book. In the download prompt, tap the cover to see it full size, or tap the folder to save it somewhere else, then tap **Download**. If you already have the book, tap **Read now** or **Download again**.

   <img width="350" alt="Download prompt" src="docs/screenshots/07-download-prompt.png" /> <img width="350" alt="Fullscreen cover" src="docs/screenshots/08-download-cover.png" /> <img width="350" alt="Being offered to read a book that's downloaded already" src="docs/screenshots/09-download-again.png" />

2. Tap **Hide** to keep downloading in the background, or **Cancel** to stop. Check on hidden downloads from **Kindle Fetch → Downloads**, or by tapping the book again. It keeps up with them while it's open, and lists the last 10 finished, to read, and any that failed, to try again, until KOReader closes.

   <img width="350" alt="Download progress" src="docs/screenshots/10-download-progress.png" /> <img width="350" alt="Downloading a book, hiding it and reopening it" src="docs/gifs/downloading.gif" />

3. When it's done, tap **Read now**, or **Show folder**, **Collections…** or **Book information**.

   <img width="350" alt="Read now prompt" src="docs/screenshots/11-download-finished.png" /> <img width="350" alt="Reading the downloaded book" src="docs/screenshots/12-reading.png" />

### About each site

- **Library Genesis** is the only site that sorts books into fiction, non-fiction, comics and so on. AZW3 books download as AZW, which KOReader opens.
- **Z-Library** needs an account. Tap it in **Sites**, where it says *(log in)*, and enter your email and password. KindleFetch keeps the login key Z-Library gives it, not your password. Accounts have a daily download limit, and KindleFetch tells you when you've reached it.

  <img width="350" alt="Logging in to Z-Library, then searching it and downloading a book" src="docs/gifs/z-library.gif" />

- **Internet Archive** only offers books anyone can download (not borrowable ones). These are mostly older, scanned books whose EPUBs were made by text recognition, so they can contain mistakes. It doesn't report file sizes, so the size shows once the download starts. Where one entry holds several books, such as volumes, KindleFetch asks which to download.

  <img width="350" alt="Searching Internet Archive, then downloading a book" src="docs/gifs/internet-archive.gif" />

- **Project Gutenberg** has over 75,000 free public-domain ebooks in EPUB, MOBI and TXT. Its audiobooks are left out.

### Your own libraries

**Settings → Your Libraries → Add a library…** adds a server with an OPDS catalogue that can be searched for books, such as Calibre's content server or Calibre-Web. Enter its address (e.g. `192.168.1.10:8080`), plus a username and password if it needs one. KindleFetch finds the catalogue, adds the library to the top of **Sites**, and asks which one to add if Calibre has several. Tap a library in the settings to rename, edit or remove it.

<img width="350" alt="Your Libraries in the settings" src="docs/screenshots/24-libraries.png" /> <img width="350" alt="Adding a library" src="docs/screenshots/25-library-add.png" /> <img width="350" alt="Books found in a Calibre library" src="docs/screenshots/26-library-search-results.png" />

- **Calibre**: start the server with **Connect/share → Start Content server** (port 8080 by default). Calibre doesn't record books' languages, so they show as *Unknown* when filtering, although your language settings still apply to the search. AZW3 books download as AZW, which KOReader opens.
- **Calibre-Web** uses port 8083 by default.
- **Kavita**, **Komga** and **COPS** can be added, but searching them only lists series or categories, which KindleFetch can't open.
- A library on your home network can't be reached away from home. KindleFetch says so once, then only lists it at the end of the results.

## Settings

**Search → Kindle Fetch → Settings**

<img width="350" alt="Settings" src="docs/screenshots/16-settings.png" /> <img width="350" alt="Changing the settings" src="docs/gifs/settings.gif" />

| Setting | What it does | Default |
| --- | --- | --- |
| Preferred Languages | Languages to search in | English, and KOReader's own language |
| Preferred File Types | Formats to search for: ebooks (EPUB, MOBI, AZW, FB2, PRC), comics (CBR, CBZ), documents (PDF, TXT, RTF, DOC, DOCX, ODT, DJVU), images (JPG, TIF, PDB) and web (CHM, HTM, HTML, HTMLZ). Of a book your library has in several, it offers the first of these that's ticked | All |
| Preferred Book Types | Library Genesis only: fiction, non-fiction, comics, magazines, scientific articles, standards | All |
| Show Book Covers | Show covers in search results and when downloading | On |
| Your Libraries | Add, edit or remove your own libraries | — |
| Z-Library Account | Log in or out | — |
| Download Folder | Where books are saved | Home folder, or `/mnt/us/documents` |
| Keep Searches For | How long search results are cached | 14 days |
| Clear Cache | Forget saved searches, mirrors and covers | — |
| Check for Updates Automatically | Check for plugin and curl updates at most once a day | On |
| Choose Version | Install any version from v0.4 on, and stay on it: this turns off **Check for Updates Automatically** | The one installed |
| Advanced → Encrypted DNS | Look sites up with Cloudflare's DNS over HTTPS instead of the network's DNS, which may be blocking them. Needs curl 7.62+ | Off |
| Advanced → HTTP Proxy | KOReader's HTTP proxy, e.g. `http://proxy.example:8080`, used for everything but libraries on your home network | Off |
| Advanced → Keep Mirrors For | How long site addresses are cached | 7 days |

Hold a setting to see what it does. In the lists of languages and types, **Untick all** clears every tick, and tapping a heading ticks or unticks its whole group.

<img width="350" alt="Choosing the download folder" src="docs/screenshots/18-settings-download-folder.png" /> <img width="350" alt="Preferred languages" src="docs/screenshots/19-settings-languages.png" /> <img width="350" alt="Preferred file types" src="docs/screenshots/20-settings-file-types.png" /> <img width="350" alt="Preferred book types" src="docs/screenshots/21-settings-book-types.png" /> <img width="350" alt="How long searches are kept" src="docs/screenshots/23-settings-cache.png" /> <img width="350" alt="Search results without covers" src="docs/screenshots/17-search-results-without-covers.png" /> <img width="350" alt="Choosing a version to install" src="docs/screenshots/32-settings-version.png" />

If a site has books but none match your languages and file types, KindleFetch says so and offers to change them, keep searching or choose other sites. Internet Archive only has EPUB, MOBI, PDF, DJVU, TXT, CBZ and CBR.

<img width="350" alt="Being told that Internet Archive has none of the file types chosen" src="docs/screenshots/22-search-none-chosen.png" />

## Troubleshooting

### Library Genesis can't be found on this network

Many networks and internet providers block Library Genesis. To check, try opening [libgen.li](https://libgen.li) on a phone or computer on the same network. If it doesn't load there either, try:

- **Encrypted DNS** in the settings, under **Advanced** (KindleFetch offers this when it can't reach any mirror)
- another network, such as a phone's hotspot
- a different DNS server on your router, such as 1.1.1.1 or 8.8.8.8
- a proxy (**HTTP Proxy** in the settings, under **Advanced**) or VPN

### The on-screen keyboard doesn't show

KOReader hides it when it finds a keyboard connected, which it also looks for on Kindles since v2026.07. To show it anyway, turn on **Settings → Device → Keyboard → Show virtual keyboard** in KOReader's menu. **Kindle Fetch → Diagnostics** says whether this is why.

### Your library can't be added or reached

- Make sure the server is running and the e-reader is on the same network.
- Open its address on a phone or computer, e.g. `http://192.168.1.10:8080`. Calibre shows its address under **Connect/share**.
- Allow the port through the computer's firewall.
- If the login is rejected, check it in Calibre's **Preferences → Sharing over the net → User accounts** (or Calibre-Web's users). Calibre can lock a device out for a while after several wrong passwords.
- HTTPS with a self-signed certificate isn't supported, so use the `http://` address on your home network.

### Updating curl fails

On Kindles with an older curl, KindleFetch offers to update it. If that fails, you can install it by hand:

1. On a computer, download [`curl-armhf`](https://github.com/moparisthebest/static-curl/releases/download/v8.21.0/curl-armhf) and copy it to the root of the Kindle's USB storage (next to `documents`).
2. Open a terminal on the Kindle: KOReader's (**Tools → More tools → Terminal emulator**), kterm, or SSH (**Settings → Network → SSH server**).
3. Check that it runs. It should print `curl 8.21.0`:

   ```sh
   cp /mnt/us/curl-armhf /tmp/curl && chmod +x /tmp/curl && /tmp/curl --version
   ```

4. Install it, keeping a backup of the old one, then restart KOReader:

   ```sh
   mntroot rw
   [ -f /usr/bin/curl.system.bak ] || cp /usr/bin/curl /usr/bin/curl.system.bak
   cp /tmp/curl /usr/bin/curl
   chmod 755 /usr/bin/curl
   mntroot ro
   ```

To restore the old curl: `mntroot rw && cp /usr/bin/curl.system.bak /usr/bin/curl && mntroot ro`.

### Anything else

Report it with **Kindle Fetch → [Send feedback](#feedback)**.

For more detail, open **Kindle Fetch → Diagnostics** and tap **Test connection** to see which sites the device can reach, or whether the Wi-Fi needs logging into first. Then **Copy** or **Save** the report (saved as `kindlefetch-diagnostics.txt` in KOReader's folder) and attach it to an [issue](https://github.com/william-spongberg/KindleFetch.koplugin/issues). It contains versions, settings and recent logs, which name what you lately searched for and downloaded, but nothing that would give access to your accounts. KOReader's `crash.log` is also useful.

<img width="350" alt="Kindle Fetch's diagnostics" src="docs/screenshots/27-diagnostics.png" />

## Feedback

**Kindle Fetch → Send feedback** posts to this repository's [issues](https://github.com/william-spongberg/KindleFetch.koplugin/issues), without a GitHub account:

- **Report a problem** comes with your device, versions and the latest errors, without the names of books. Tick the box to include your settings and log, which do name them.
- **Suggest a feature** comes with only your device and versions.

It's posted without your name, for anyone to read. You can send 3 a day, and what you typed is saved until it's sent.

<img width="350" alt="Reporting a problem" src="docs/screenshots/33-feedback.png" />

## Contributing

Contributions are welcome. Open an issue or a pull request. See [DEVELOPMENT.md](DEVELOPMENT.md) for running KindleFetch on your computer, testing, the code layout and releasing.

## Attribution

Forked from [justrals/KindleFetch](https://github.com/justrals/KindleFetch), with a focus on ease of use. Anna's Archive isn't supported, as it blocks automated access.

## License

MIT

## Disclaimer

KindleFetch downloads books from third-party sites and your own libraries. Make sure you have the legal right to download any content and respect copyright law where you live. The authors accept no liability for misuse.
