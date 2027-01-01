#!/bin/bash
# pihole-stack self-update [--check|--yes]: newer release of pihole-stack itself? Downloads it and runs its installer.
#   --check   only say whether there is one
#   --yes     install it without asking
#   --offer   used by the pihole-stack command: ask only if there is a newer one.
#             Exit code 0: updated, 3: nothing to do or declined, anything else: the update failed
set -uo pipefail
REPO=magicdude4eva/pihole-unbound-redis-failover
DIR=/opt/pihole-stack
fail() { echo "✗ $*" >&2; exit 1; }
mode=${1:-ask}; mode=${mode#--}
case "$mode" in ask|check|yes|offer) ;; *) echo "Usage: pihole-stack self-update [--check|--yes]"; exit 2 ;; esac
[ "$mode" = check ] || [ "$(id -u)" -eq 0 ] || fail "Run as root."

have=$(cat "$DIR/VERSION" 2>/dev/null) || have=0      # installed before there were versions
# Short timeouts: "pihole-stack check" must not hang here when DNS is what is broken.
# The release page redirects to the newest version. GitHub's API would refuse after 60 requests per hour and address.
latest=$(curl -fsSLI --connect-timeout 3 -m 8 -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest" 2>/dev/null | sed -nE 's|.*/tag/v([0-9]+\.[0-9]+\.[0-9]+)$|\1|p')
if [ -z "$latest" ]; then
  [ "$mode" = offer ] && { echo "! Could not check for a newer pihole-stack."; exit 3; }
  fail "Could not read the latest release from GitHub."
fi
if ! dpkg --compare-versions "$latest" gt "$have"; then
  [ "$mode" = offer ] && exit 3
  echo "✓ pihole-stack $have is current (latest release: $latest)."; exit 0
fi

echo "There is a newer version of pihole-stack."
echo "  Installed: ${have/#%0/unknown}"
echo "  Latest:    $latest   https://github.com/$REPO/releases/tag/v$latest"
[ "$mode" = check ] && { echo "  Install it: sudo pihole-stack self-update"; exit 0; }
if [ "$mode" != yes ]; then
  echo "  The update runs the installer with your saved settings. It restarts only what changed;"
  echo "  if that includes Pi-hole or Unbound, DNS stops for a few seconds."
  a=""; read -r -t 30 -p "Install v$latest now? (yes/no) " a < /dev/tty || { a=no; echo; }   # no answer in 30 s: no
  [[ "$a" == [Yy]* ]] || { echo "Not updated."; [ "$mode" = offer ] && exit 3; exit 0; }
fi

work=$(mktemp -d /var/tmp/pihole-stack.XXXXXX) || fail "No temporary folder."
trap 'rm -rf "$work"' EXIT
mkdir "$work/src"
curl -fsSL -m 120 --retry 3 --retry-all-errors -o "$work/src.tar.gz" "https://github.com/$REPO/archive/refs/tags/v$latest.tar.gz" \
  && tar -xzf "$work/src.tar.gz" -C "$work/src" --strip-components=1 || fail "Download failed. Nothing was changed."
[ "$(cat "$work/src/VERSION" 2>/dev/null)" = "$latest" ] || fail "The download is not version $latest. Nothing was changed."
# Keep the Unbound that runs now, even if it was switched with build-unbound after the installation.
if [ -L "$DIR/unbound/current" ]; then export UNBOUND_SOURCE=build; else export UNBOUND_SOURCE=package; fi
bash "$work/src/install.sh" --yes || fail "The installer of v$latest reported a problem, see above. Run: pihole-stack check"
echo "✓ pihole-stack $latest is installed."
