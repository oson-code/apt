#!/usr/bin/env bash
# Builds the signed OSONCODE APT repository from the .deb files attached to the GitHub releases
# of the products in products.txt (run by .github/workflows/publish.yml and scripts/test-repo.sh):
#   scripts/build-repo.sh OUT_DIR URL
# URL is where OUT_DIR will be served. Needs gh (GH_TOKEN in CI), dpkg-dev and gpg. It signs with
# SIGNING_KEY (a key ID or fingerprint), or with the first secret key in the keyring.
# KEEP (default 3) is how many of each product's latest releases go in, so that users can go back
# with apt install PACKAGE=VERSION. PRODUCTS names another list than products.txt.
# OUT_DIR gets:
#   dists/stable/main/binary-<arch>/Packages   the indexes, signed as dists/stable/InRelease
#   pool/main/<letter>/<package>/*.deb
#   osoncode.sources   the apt source with the public key in it: the one file users need
#   osoncode.gpg       the public key on its own
#   packages.txt       the checksum and path of every .deb, to tell whether anything changed
#   index.html         web/index.html with the install commands and the packages filled in
set -euo pipefail
umask 022

[ $# -eq 2 ] || { echo "usage: $0 OUT_DIR URL" >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT=$1
URL=${2%/}
KEEP=${KEEP:-3}
PRODUCTS=${PRODUCTS:-$ROOT/products.txt}
NAME=osoncode
SUITE=stable
COMPONENT=main
KEY=${SIGNING_KEY:-$(gpg --list-secret-keys --with-colons | awk -F: '$1 == "fpr" { print $10; exit }')}

[ -n "$KEY" ] || { echo "No secret key to sign with." >&2; exit 1; }
[ -z "$(ls -A "$OUT" 2>/dev/null)" ] || { echo "$OUT is not empty." >&2; exit 1; }
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# A warning that GitHub Actions also shows on the run's summary page.
warn() { echo "::warning::$*" >&2; }

# Downloads the .deb files of one release into the pool, after checking them against the
# release's SHA256SUMS. A release without .deb files is skipped; one whose checksums are missing
# or wrong is left out with a warning, so that it does not hold back the other products.
add_release() {
    local repo=$1 tag=$2 dir="$WORK/$1/$2" names deb pkg dest
    local -a debs
    # Not read through <(…), which would hide a failed request as a release without .deb files.
    names=$(gh release view "$tag" --repo "$repo" --json assets \
        --jq '.assets[].name | select(endswith(".deb"))')
    [ -n "$names" ] || return 0
    mapfile -t debs <<<"$names"
    mkdir -p "$dir"
    if ! gh release download "$tag" --repo "$repo" --dir "$dir" --pattern '*.deb' --pattern SHA256SUMS; then
        warn "$repo $tag: download failed, left out"
        return 0
    fi
    for deb in "${debs[@]}"; do
        if ! grep -q "^[0-9a-f]\{64\}  $deb\$" "$dir/SHA256SUMS" 2>/dev/null; then
            warn "$repo $tag: SHA256SUMS does not list $deb, release left out"
            return 0
        fi
    done
    if ! (cd "$dir" && sha256sum --quiet -c --ignore-missing SHA256SUMS); then
        warn "$repo $tag: checksums do not match, release left out"
        return 0
    fi
    for deb in "${debs[@]}"; do
        pkg=$(dpkg-deb -f "$dir/$deb" Package)
        dest="$OUT/pool/$COMPONENT/${pkg:0:1}/$pkg"
        mkdir -p "$dest"
        if [ -e "$dest/$deb" ] && ! cmp -s "$dir/$deb" "$dest/$deb"; then
            echo "$deb is in two releases with different contents." >&2
            exit 1
        fi
        install -m644 "$dir/$deb" "$dest/$deb"
        echo "  $repo $tag: $deb"
    done
}

echo "Collecting packages:"
grep -v -e '^#' -e '^[[:space:]]*$' "$PRODUCTS" | while read -r repo; do
    gh release list --repo "$repo" --exclude-drafts --exclude-pre-releases --limit "$KEEP" \
        --json tagName --jq '.[].tagName' | while read -r tag; do
        add_release "$repo" "$tag"
    done
done
[ -d "$OUT/pool" ] || { echo "No product release has any .deb file." >&2; exit 1; }

cd "$OUT"
# "all" packages appear in each architecture's index, so they need no index of their own.
ARCHS=$(find pool -name '*.deb' -exec dpkg-deb -f {} Architecture \; | grep -vx all | sort -u | xargs)
[ -n "$ARCHS" ] || ARCHS=amd64

for arch in $ARCHS; do
    dir=dists/$SUITE/$COMPONENT/binary-$arch
    mkdir -p "$dir"
    dpkg-scanpackages --arch "$arch" --multiversion pool >"$dir/Packages" 2>/dev/null
    gzip -9kn "$dir/Packages"
done

# apt-ftparchive would write this too, but it is not on every machine (apt-utils), and apt needs
# only these fields and the SHA256 list.
{
    cat <<EOF
Origin: OSONCODE
Label: OSONCODE
Suite: $SUITE
Codename: $SUITE
Date: $(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S UTC')
Architectures: $ARCHS
Components: $COMPONENT
Description: OSONCODE packages for Ubuntu and Debian
SHA256:
EOF
    (cd "dists/$SUITE" && find "$COMPONENT" -type f | sort | while read -r f; do
        printf ' %s %8d %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$(stat -c%s "$f")" "$f"
    done)
} >"dists/$SUITE/Release"

sign() { gpg --batch --yes --local-user "$KEY" --digest-algo SHA512 "$@"; }
sign --clearsign -o "dists/$SUITE/InRelease" "dists/$SUITE/Release"
sign --detach-sign --armor -o "dists/$SUITE/Release.gpg" "dists/$SUITE/Release"

gpg --export --export-options export-minimal "$KEY" >"$NAME.gpg"
# Signed-By can hold the key itself (apt 2.4 and later, so Ubuntu 22.04 and Debian 12 on), which
# saves users a second download. Its lines are indented, and an empty line is written as " .".
# No Architectures line: apt takes the machine's own, and the Release file says which there are.
{
    cat <<EOF
Types: deb
URIs: $URL
Suites: $SUITE
Components: $COMPONENT
Signed-By:
EOF
    gpg --armor --export --export-options export-minimal "$KEY" | sed 's/^$/./; s/^/ /'
} >"$NAME.sources"

find pool -name '*.deb' | sort | xargs sha256sum >packages.txt

# The table of packages for the web page: per package, the newest version, the architectures and
# the description and homepage of that version.
html() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'; }
rows=$WORK/rows.html
for dir in pool/$COMPONENT/*/*/; do
    newest=$(for deb in "$dir"*.deb; do printf '%s\t%s\n' "$(dpkg-deb -f "$deb" Version)" "$deb"; done |
        sort -V -k1,1 | tail -1 | cut -f2)
    pkg=$(dpkg-deb -f "$newest" Package)
    version=$(dpkg-deb -f "$newest" Version)
    archs=$(for deb in "$dir"*.deb; do
        [ "$(dpkg-deb -f "$deb" Version)" = "$version" ] && dpkg-deb -f "$deb" Architecture
    done | sort -u | xargs)
    summary=$(dpkg-deb -f "$newest" Description | head -1)
    homepage=$(dpkg-deb -f "$newest" Homepage)
    name=$(printf '%s' "$pkg" | html)
    [ -z "$homepage" ] || name="<a href=\"$(printf '%s' "$homepage" | html)\">$name</a>"
    printf '        <tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>\n' \
        "$name" "$(printf '%s' "$version" | html)" "$archs" "$(printf '%s' "$summary" | html)"
done >"$rows"
fingerprint=$(gpg --with-colons --fingerprint "$KEY" | awk -F: '$1 == "fpr" { print $10; exit }')
awk -v url="$URL" -v fpr="$fingerprint" -v rows="$rows" '
    /^[[:space:]]*@PACKAGES@[[:space:]]*$/ { while ((getline line < rows) > 0) print line; next }
    { gsub(/@URL@/, url); gsub(/@FINGERPRINT@/, fpr); print }
' "$ROOT/web/index.html" >index.html

echo
find . -type f | sort
