#!/bin/sh
# Uses the repository the way a user does, from a clean Ubuntu or Debian container that has
# osoncode.sources in /etc/apt/sources.list.d: apt update must accept the signed index, and each
# package given must install with its dependencies and find every library its programs link.
# A package whose dependencies this release does not have is reported, not failed: the products
# decide which releases they support. Run as root by scripts/test-repo.sh.
#   scripts/check-repo.sh URL PACKAGE...
set -eu

URL=$1
shift
export DEBIAN_FRONTEND=noninteractive
fail() {
    echo "FAIL: $*" >&2
    exit 1
}
SYSTEM=$(. /etc/os-release && echo "$PRETTY_NAME")
echo "== $SYSTEM"
log=$(mktemp)

apt-get update >"$log" 2>&1 || {
    cat "$log"
    fail "apt update"
}
# apt only warns about some problems with a repository, such as a weak signature.
if grep -E '^(W|E):' "$log" | grep -F "$URL"; then
    fail "apt update warns about the repository"
fi
echo "apt update accepts $URL"

installed=0
for pkg in "$@"; do
    if ! apt-get install -s --no-install-recommends "$pkg" >"$log" 2>&1; then
        echo "$pkg: not installable here, $(grep -m1 -E 'Depends:' "$log" | sed 's/^ *//')"
        continue
    fi
    apt-get install -y --no-install-recommends "$pkg" >"$log" 2>&1 || {
        cat "$log"
        fail "apt install $pkg"
    }
    [ "$(dpkg-query -W -f '${Status}' "$pkg")" = "install ok installed" ] || fail "$pkg is not installed"
    apt-cache policy "$pkg" | grep -A1 '^ \*\*\*' | grep -qF "$URL" || fail "$pkg did not come from $URL"
    for bin in $(dpkg -L "$pkg" | grep -E '^/usr/(s?bin|libexec)/[^/]+$'); do
        [ -f "$bin" ] && [ -x "$bin" ] || continue
        # Not every "not found" line: before glibc 2.39, ldd also names weak versions.
        missing=$(ldd "$bin" 2>/dev/null | awk '/=> not found/ {print $1}')
        [ -z "$missing" ] || fail "$bin cannot find" $missing
    done
    echo "$pkg: installed $(dpkg-query -W -f '${Version}' "$pkg")"
    installed=$((installed + 1))
done
[ "$installed" -gt 0 ] || fail "no package installs on $SYSTEM"
