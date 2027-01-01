#!/bin/bash
# Builds the latest Unbound release next to Debian's package and switches the service to it.
#   build-unbound.sh [--yes] [VERSION]     build, check, switch; back to the previous one if a check fails
#   build-unbound.sh --force               build the latest release even if Debian's package is just as new
#   build-unbound.sh --remove              use Debian's package again
# Debian's package stays installed: it brings the user, the service and a fallback, and apt never overwrites this build.
set -euo pipefail
BASE=/opt/pihole-stack/unbound
DROPIN=/etc/systemd/system/unbound.service.d/pihole-stack-build.conf
KEYS=/opt/pihole-stack/keys/nlnetlabs-releases-g2.asc
TOOLS="unbound unbound-control unbound-checkconf unbound-anchor"
fail() { echo "✗ $*" >&2; exit 1; }
retry() {           # retry COMMAND... : up to 3 times. apt's own retries don't cover every dropped connection.
  local i; for i in 5 10; do "$@" && return 0; echo "  ! Failed, trying again in $i seconds: $1 $2" >&2; sleep "$i"; done; "$@"
}
[ "$(id -u)" -eq 0 ] || fail "Run as root."

use_package() {
  local t; rm -f "$DROPIN" "$BASE/current"; for t in $TOOLS; do rm -f "/usr/local/sbin/$t"; done
  systemctl daemon-reload; systemctl restart unbound
}
use_build() {
  local t; ln -sfn "$BASE/$1" "$BASE/current"
  for t in $TOOLS; do ln -sf "$BASE/current/sbin/$t" "/usr/local/sbin/$t"; done
  mkdir -p "$(dirname "$DROPIN")"
  printf '# pihole-stack: run the self-built Unbound\n[Service]\nExecStart=\nExecStart=%s/current/sbin/unbound -d -p -c /etc/unbound/unbound.conf\n' "$BASE" > "$DROPIN"
  systemctl daemon-reload; systemctl restart unbound
}
healthy() {
  local i
  for i in $(seq 1 20); do dig @127.0.0.1 -p 5335 example.com +short +time=3 +tries=1 | grep -cE '^[0-9.]+$' >/dev/null && break; [ "$i" -lt 20 ] || { echo "example.com does not resolve"; return 1; }; sleep 1; done
  dig @127.0.0.1 -p 5335 sigfail.verteiltesysteme.net +time=5 | grep -c 'status: SERVFAIL' >/dev/null || { echo "DNSSEC check failed"; return 1; }
}

yes=0 force=0 want=""
for a in "$@"; do
  case "$a" in
    --yes) yes=1 ;;
    --force) force=1 ;;
    --remove) [ -L "$BASE/current" ] || fail "No self-built Unbound in use."; use_package; healthy || fail "Check: systemctl status unbound"; echo "✓ Debian's Unbound is in use again."; exit 0 ;;
    [0-9]*.[0-9]*.[0-9]*) want=$a ;;
    *) fail "Unknown argument: $a" ;;
  esac
done

named=$want
if [ -z "$want" ]; then
  # The release page redirects to the newest version. GitHub's API would refuse after 60 requests per hour and address.
  want=$(curl -fsSLI -m 20 --retry 3 --retry-all-errors -o /dev/null -w '%{url_effective}' https://github.com/NLnetLabs/unbound/releases/latest) || fail "GitHub not reachable."
  want=${want##*/release-}
fi
[[ "$want" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Unexpected version: $want"
old=""; [ -L "$BASE/current" ] && old=$(basename "$(readlink "$BASE/current")")
[ "$old" = "$want" ] && { echo "✓ Unbound $want is already in use."; exit 0; }
# A version given by name is always built.
if [ -z "$old" ] && [ -z "$named" ] && [ "$force" -eq 0 ]; then
  deb=$(dpkg-query -W -f '${Version}' unbound 2>/dev/null) || deb=""
  up=${deb#*:}; up=${up%-*}; up=${up%%[+~]*}      # 1:1.26.3+dfsg-0+deb13u1 -> 1.26.3
  if [ -n "$up" ] && dpkg --compare-versions "$up" ge "$want"; then
    echo "✓ Debian's package ($deb) is already as new as the latest release ($want). Nothing to build."
    echo "  To build it anyway: pihole-stack build-unbound --force"; exit 0
  fi
fi

echo "Building Unbound $want (now: ${old:-Debian package})"
DEBIAN_FRONTEND=noninteractive retry apt-get install -y -qq --no-install-recommends build-essential pkg-config bison flex gnupg gpgv \
  libssl-dev libexpat1-dev libevent-dev libhiredis-dev libnghttp2-dev libsystemd-dev libprotobuf-c-dev protobuf-c-compiler libfstrm-dev >/dev/null

work=$(mktemp -d /var/tmp/unbound-build.XXXXXX); trap 'rm -rf "$work"' EXIT; cd "$work"
url=https://nlnetlabs.nl/downloads/unbound/unbound-$want.tar.gz
curl -fsSL -m 180 --retry 3 --retry-all-errors -o src.tar.gz "$url" && curl -fsSL -m 30 --retry 3 --retry-all-errors -o src.tar.gz.asc "$url.asc" || fail "Download failed."
gpg --dearmor < "$KEYS" > keys.gpg 2>/dev/null
gpgv --keyring "$work/keys.gpg" src.tar.gz.asc src.tar.gz 2> sig.txt || { cat sig.txt >&2; fail "The release is not signed by NLnet Labs' release key. Not building."; }
echo "✓ Signature: $(sed -n 's/.*Good signature from //p' sig.txt)"
mkdir src && tar -xzf src.tar.gz -C src --strip-components=1 && cd src
grep -q "^PACKAGE_VERSION='$want'" configure || fail "The signed archive is not version $want."

CFLAGS="-O2" ./configure -q --prefix="$BASE/$want" --sysconfdir=/etc --localstatedir=/var --runstatedir=/run \
  --with-conf-file=/etc/unbound/unbound.conf --with-chroot-dir= --with-pidfile=/run/unbound.pid --with-run-dir=/var/lib/unbound --with-rootkey-file=/var/lib/unbound/root.key \
  --with-libevent --with-libhiredis --with-libnghttp2 --enable-cachedb --enable-dnstap --enable-subnet --enable-systemd \
  --enable-tfo-client --enable-tfo-server --disable-shared --disable-rpath >/dev/null
make -s -j"$(nproc)" >/dev/null
"./unbound-checkconf" /etc/unbound/unbound.conf >/dev/null || fail "The new version rejects the current configuration. Nothing was changed."

if [ "$yes" -eq 0 ]; then read -r -p "Built. Switch to Unbound $want now? (yes/no) " a < /dev/tty; [ "$a" = yes ] || fail "Stopped, nothing was changed."; fi
rm -rf "${BASE:?}/$want"
make -s install-all DESTDIR="" >/dev/null 2>&1 || make -s install >/dev/null
if ! { use_build "$want" && why=$(healthy); }; then
  echo "✗ ${why:-Unbound did not start}. Going back to ${old:-Debian package}." >&2
  if [ -n "$old" ]; then use_build "$old"; else use_package; fi
  exit 1
fi
# keep this version and the previous one
find "$BASE" -mindepth 1 -maxdepth 1 -type d ! -name "$want" ! -name "${old:-$want}" -exec rm -rf {} +
echo "✓ Unbound $("$BASE/current/sbin/unbound" -V | awk 'NR==1{print $2}') is in use."
