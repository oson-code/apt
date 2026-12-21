#!/usr/bin/env bash
# Tests the repository end to end, without the real signing key or GitHub Pages: builds it from
# the products' current GitHub releases with a throwaway key, serves it over HTTP from a
# container, and has a clean container of each release below add it and install every package
# from it (scripts/check-repo.sh). Needs Docker and gh.
#   scripts/test-repo.sh [IMAGE...]     default: the images below
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMAGES=(ubuntu:22.04 ubuntu:24.04 ubuntu:26.04 debian:12 debian:13)
[ $# -eq 0 ] || IMAGES=("$@")
OUT=$ROOT/target/test-repo
URL=http://repo:8080

rm -rf "$OUT"
mkdir -p "$OUT/gnupg"
chmod 700 "$OUT/gnupg"
export GNUPGHOME=$OUT/gnupg
unset SIGNING_KEY
gpg --batch --quiet --passphrase '' --quick-gen-key "OSONCODE APT test key" ed25519 sign never 2>/dev/null
echo "Building the repository, log: $OUT/build.log"
"$ROOT/scripts/build-repo.sh" "$OUT/site" "$URL" >"$OUT/build.log" 2>&1 || {
    cat "$OUT/build.log" >&2
    exit 1
}
grep '^  ' "$OUT/build.log"
# The containers are amd64, so the packages for amd64.
mapfile -t packages < <(awk '/^Package:/ {print $2}' "$OUT/site/dists/stable/main/binary-amd64/Packages" | sort -u)

net=osoncode-apt-test-$$
docker network create "$net" >/dev/null
server=""
cleanup() {
    [ -z "$server" ] || docker rm -f "$server" >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
}
trap cleanup EXIT
server=$(docker run -d --rm --network "$net" --network-alias repo -v "$OUT/site:/srv:ro" \
    busybox httpd -f -p 8080 -h /srv)

failed=()
for image in "${IMAGES[@]}"; do
    log="$OUT/${image//[:\/]/-}.log"
    echo
    if docker run --rm --network "$net" \
        -v "$OUT/site/osoncode.sources:/etc/apt/sources.list.d/osoncode.sources:ro" \
        -v "$ROOT/scripts/check-repo.sh:/check-repo.sh:ro" \
        "$image" sh /check-repo.sh "$URL" "${packages[@]}" >"$log" 2>&1; then
        grep -v '^apt update' "$log"
    else
        echo "== $image FAILED: $(grep -m1 '^FAIL' "$log" || tail -1 "$log")"
        echo "   log: $log"
        failed+=("$image")
    fi
done
echo
[ ${#failed[@]} -eq 0 ] || { echo "Failed on: ${failed[*]}" >&2; exit 1; }
echo "The repository works on: ${IMAGES[*]}"
