#!/usr/bin/env bash
# Writes a Shields endpoint badge (https://shields.io/badges/endpoint-badge) for each site Kindle Fetch searches into
# the folder given, checking each of its mirrors: up (green) where all answer as the site does, how many are (yellow)
# where only some do, maintenance (orange) where none do but one answers 503, and down (red) otherwise. Run hourly by
# site-status.yml, which serves them from the badges branch. Open Slum can't be asked, as it blocks GitHub's servers.
#
# Usage: .github/site-status.sh out_dir

set -uo pipefail

out="${1:?usage: site-status.sh out_dir}"
mkdir -p "${out}"
jar=$(mktemp)
trap 'rm -f "${jar}"' EXIT

# how the address answers: up where it's the site, with expected in its answer, maintenance where it's 503, else down
check() {
    local body code
    rm -f "${jar}"
    # (with the cookies it sets, as Z-Library only answers once its own comes back)
    body=$(curl -s -L -m 30 -A "Mozilla/5.0" -c "${jar}" -b "${jar}" -w '\n%{http_code}' "$1")
    code=${body##*$'\n'}
    if [[ ${code} == 200 && ${body} == *"$2"* ]]; then
        echo up
    elif [[ ${code} == 503 ]]; then
        echo maintenance
    else
        echo down
    fi
}

# write the badge for the site, by its file name and label, from how each of its mirrors answered
badge() {
    local file=$1 label=$2
    shift 2
    local up=0 maintenance=0 message color
    for result in "$@"; do
        case "${result}" in
            up) up=$((up + 1)) ;;
            maintenance) maintenance=$((maintenance + 1)) ;;
        esac
    done
    if [[ ${up} -eq $# ]]; then
        message=up color=brightgreen
    elif [[ ${up} -gt 0 ]]; then
        message="${up}/$# mirrors up" color=yellowgreen
    elif [[ ${maintenance} -gt 0 ]]; then
        message=maintenance color=orange
    else
        message=down color=red
    fi
    printf '{"schemaVersion": 1, "label": "%s", "message": "%s", "color": "%s"}\n' \
        "${label}" "${message}" "${color}" >"${out}/${file}.json"
    echo "${label}: ${message} ($*)"
}

# the mirrors known when Kindle Fetch was released (see api/urlapi.lua), and any others Wikipedia lists, searched
mirrors=(libgen.li libgen.vg libgen.la libgen.bz libgen.gl)
for listed in $(curl -s -m 30 -A "Mozilla/5.0" "https://en.wikipedia.org/wiki/Library_Genesis" \
    | grep -oE '<li>\s*libgen\.[a-z.-]+\s*</li>' | grep -oE 'libgen\.[a-z.-]+'); do
    [[ " ${mirrors[*]} " == *" ${listed} "* ]] || mirrors+=("${listed}")
done
results=()
for mirror in "${mirrors[@]}"; do
    results+=("$(check "https://${mirror}/index.php?req=dune&res=25" 'id="tablelibgen"')")
done
badge libgen "Library Genesis" "${results[@]}"

# its API, which answers without logging in (see ui/diagnostics.lua), at each address built in (see api/urlapi.lua)
results=()
for address in z-lib.sk z-lib.gl z-library.sk z-lib.gd 1lib.sk library-access.sk go-to-library.sk; do
    results+=("$(check "https://${address}/eapi/info/languages" '"success"')")
done
badge zlib "Z-Library" "${results[@]}"

badge archive "Internet Archive" "$(check \
    "https://archive.org/advancedsearch.php?q=identifier%3Aemma00aust&fl%5B%5D=identifier&rows=1&output=json" \
    '"numFound"')"

badge gutenberg "Project Gutenberg" "$(check "https://www.gutenberg.org/ebooks/1342.opds" "<feed")"
