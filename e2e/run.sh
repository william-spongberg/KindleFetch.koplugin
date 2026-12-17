#!/usr/bin/env bash
# Runs KindleFetch's end-to-end tests in a real KOReader, without a window, for each emulated device.
# These search Library Genesis, Internet Archive and Z-Library and download real books, so they need internet access
# and aren't run in CI. Z-Library's are skipped unless KINDLEFETCH_ZLIB_EMAIL and KINDLEFETCH_ZLIB_PASSWORD are set,
# the libraries' unless Calibre is installed, whose content server they search, and the torrent libraries' unless
# Transmission is (transmission-daemon, -create, -remote and -show), which seeds a torrent from this computer alone.
#
# Usage: e2e/run.sh [-p profile]... [-k koreader_dir] [filter]
#   -p profile       device to emulate (kindle, kindle-paperwhite, kobo-aura-one, android), can be repeated;
#                    all of them by default
#   -k koreader_dir  a KOReader folder to use (e.g. an emulator built with ./kodev build, in
#                    koreader/koreader-emulator-*/koreader), instead of the KOReader Flatpak
#   filter           only run tests whose name contains this
#
# Screenshots and downloaded books end up in e2e/.tmp/<profile>/, along with KOReader's log.

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
profiles=()
koreader_dir=""

usage() {
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
}

while getopts "p:k:h" opt; do
    case "${opt}" in
        p) profiles+=("${OPTARG}") ;;
        k) koreader_dir="$(cd "${OPTARG}" && pwd)" ;;
        h) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
filter="${1:-}"

if [[ ${#profiles[@]} -eq 0 ]]; then
    profiles=(kindle kindle-paperwhite kobo-aura-one android)
fi

if [[ -z "${koreader_dir}" ]] && ! flatpak info rocks.koreader.KOReader >/dev/null 2>&1; then
    echo "KOReader isn't installed from Flathub (flatpak install flathub rocks.koreader.KOReader)," >&2
    echo "so pass a KOReader folder with -k, e.g. an emulator built with ./kodev build." >&2
    exit 2
fi

# the servers started for the tests, stopped once they're over
servers=()
trap 'if [[ ${#servers[@]} -gt 0 ]]; then kill "${servers[@]}" 2>/dev/null; fi' EXIT

# Pride and Prejudice from Project Gutenberg, for the libraries to hold, kept from one run to the next
pride="${repo}/e2e/.tmp/calibre/pride.epub"
fetch_pride() {
    mkdir -p "$(dirname "${pride}")"
    [[ -s "${pride}" ]] || curl -fsSL -o "${pride}" "https://www.gutenberg.org/ebooks/1342.epub.noimages"
}

# serve a library holding Pride and Prejudice for e2e/library_e2e.lua, with a Digest login, unless Calibre is open
calibre_vars=()
if command -v calibre-server >/dev/null 2>&1 && command -v calibredb >/dev/null 2>&1; then
    calibre="${repo}/e2e/.tmp/calibre"
    calibre_port=8399
    rm -rf "${calibre}/library" "${calibre}/users.sqlite"
    mkdir -p "${calibre}/library"
    fetch_pride || true
    if calibredb add --library-path "${calibre}/library" "${pride}" >"${calibre}/add.log" 2>&1 \
        && calibre-server --userdb "${calibre}/users.sqlite" --manage-users -- add kindlefetch "e2e password" \
            >"${calibre}/users.log" 2>&1; then
        calibre-server --port "${calibre_port}" --listen-on 127.0.0.1 --disable-use-bonjour --enable-auth \
            --userdb "${calibre}/users.sqlite" "${calibre}/library" >"${calibre}/server.log" 2>&1 &
        calibre_pid=$!
        servers+=("${calibre_pid}")
        for _ in $(seq 1 30); do
            if curl -s -o /dev/null "http://127.0.0.1:${calibre_port}/opds"; then
                calibre_vars=(
                    "E2E_CALIBRE_URL=http://127.0.0.1:${calibre_port}"
                    "E2E_CALIBRE_USER=kindlefetch"
                    "E2E_CALIBRE_PASSWORD=e2e password"
                )
                break
            fi
            if ! kill -0 "${calibre_pid}" 2>/dev/null; then
                break
            fi
            sleep 1
        done
    fi
    if [[ ${#calibre_vars[@]} -eq 0 ]]; then
        echo "Calibre's content server couldn't be started (see ${calibre}), so its tests are skipped" >&2
    fi
fi

# seed a torrent of a Calibre-like folder holding Pride and Prejudice for e2e/torrent_e2e.lua, where Transmission's
# installed, listening on this computer alone, with nothing that finds other peers or makes it seen; its tracker is
# e2e/tracker.py, on this computer too, giving only the seeder
torrent_vars=()
if command -v transmission-daemon >/dev/null 2>&1 && command -v transmission-create >/dev/null 2>&1 \
    && command -v transmission-remote >/dev/null 2>&1 && command -v transmission-show >/dev/null 2>&1; then
    seed="${repo}/e2e/.tmp/torrent"
    seed_port=51499
    seed_rpc_port=9399
    tracker_port=6979
    rm -rf "${seed}"
    book_dir="${seed}/data/Books/Jane Austen/Pride and Prejudice (1)"
    # (with Calibre's own file before it, which isn't a book, so the book starts partway through a piece)
    notes_dir="${seed}/data/Books/Anon/Notes (2)"
    mkdir -p "${seed}/config" "${book_dir}" "${notes_dir}"
    # (and a copy named by its md5, as Library Genesis' and Anna's Archive's torrents name their books)
    if fetch_pride && cp "${pride}" "${book_dir}/Pride and Prejudice - Jane Austen.epub" \
        && pride_md5=$(md5sum "${pride}" | cut -d' ' -f1) && cp "${pride}" "${seed}/data/Books/${pride_md5}.epub" \
        && head -c 3000 /dev/zero | tr '\0' 'x' >"${notes_dir}/metadata.opf" \
        && printf '%s' '{"bind-address-ipv4": "127.0.0.1", "bind-address-ipv6": "::1", "rpc-bind-address": "127.0.0.1"}' \
            >"${seed}/config/settings.json" \
        && transmission-create -o "${seed}/books.torrent" -s 64 -t "http://127.0.0.1:${tracker_port}/announce" \
            "${seed}/data/Books" >"${seed}/create.log" 2>&1; then
        transmission-daemon -f -g "${seed}/config" -w "${seed}/data" -p "${seed_rpc_port}" -P "${seed_port}" \
            -T -O -Y -M -B -C >"${seed}/daemon.log" 2>&1 &
        servers+=($!)
        for _ in $(seq 1 30); do
            if transmission-remote "${seed_rpc_port}" -a "${seed}/books.torrent" -w "${seed}/data" >/dev/null 2>&1; then
                break
            fi
            sleep 1
        done
        for _ in $(seq 1 30); do
            if transmission-remote "${seed_rpc_port}" -t 1 -i 2>/dev/null | grep -q "Percent Done: 100%"; then
                torrent_vars=(
                    "E2E_TORRENT_FILE=${seed}/books.torrent"
                    "E2E_TORRENT_MAGNET=$(transmission-show -m "${seed}/books.torrent")"
                    "E2E_TORRENT_PEER=127.0.0.1:${seed_port}"
                    "E2E_TORRENT_BOOK=${book_dir}/Pride and Prejudice - Jane Austen.epub"
                    "E2E_TORRENT_MD5_BOOK=${seed}/data/Books/${pride_md5}.epub"
                )
                if command -v python3 >/dev/null 2>&1; then
                    python3 "${repo}/e2e/tracker.py" "${tracker_port}" "127.0.0.1:${seed_port}" >"${seed}/tracker.log" 2>&1 &
                    servers+=($!)
                    torrent_vars+=("E2E_TORRENT_TRACKER=http://127.0.0.1:${tracker_port}/announce")
                fi
                break
            fi
            sleep 1
        done
    fi
    if [[ ${#torrent_vars[@]} -eq 0 ]]; then
        echo "Transmission couldn't seed the torrent (see ${seed}), so its tests are skipped" >&2
    fi
fi

status=0
for profile in "${profiles[@]}"; do
    work="${repo}/e2e/.tmp/${profile}"
    rm -rf "${work}"
    mkdir -p "${work}/koreader/plugins" "${work}/books" "${work}/screenshots"
    ln -s "${repo}/kindlefetch.koplugin" "${work}/koreader/plugins/kindlefetch.koplugin"

    env_vars=(
        "E2E_REPO=${repo}"
        "E2E_PROFILE=${profile}"
        "E2E_WORK=${work}"
        "E2E_FILTER=${filter}"
        "KO_HOME=${work}/koreader"
        "${calibre_vars[@]}"
        "${torrent_vars[@]}"
    )

    echo "== ${profile}"
    if [[ -n "${koreader_dir}" ]]; then
        run=(env "${env_vars[@]}" sh -c 'cd "$1" && exec ./luajit "$2"' sh "${koreader_dir}" "${repo}/e2e/runner.lua")
    else
        flatpak_env=()
        for var in "${env_vars[@]}"; do
            flatpak_env+=("--env=${var}")
        done
        run=(flatpak run --command=sh "${flatpak_env[@]}" rocks.koreader.KOReader
             -c 'cd /app/lib/koreader && exec ./luajit "$1"' sh "${repo}/e2e/runner.lua")
    fi

    # show the results, keeping KOReader's log in a file
    set +e
    "${run[@]}" 2>&1 | tee "${work}/koreader.log" | sed -n 's/^E2E|//p'
    result=${PIPESTATUS[0]}
    set -e
    if [[ ${result} -ne 0 ]]; then
        echo "   KOReader's log: ${work}/koreader.log"
        status=1
    fi
done

exit ${status}
