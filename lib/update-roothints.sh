#!/bin/bash
# Refreshes Unbound's root hints and DNSSEC trust anchor. Started monthly by pihole-stack-roothints.timer.
# A failed or odd download never replaces the working file. Unbound reloads only after a real change and keeps its cache.
set -uo pipefail
HINTS=/var/lib/unbound/root.hints
KEY=/var/lib/unbound/root.key
URL=https://www.internic.net/domain/named.root
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }
tmp=$(mktemp /var/lib/unbound/root.hints.XXXXXX) || exit 1
trap 'rm -f "$tmp"' EXIT

curl -fsSL --max-time 60 --retry 2 -o "$tmp" "$URL" || { echo "Download failed, keeping the current root.hints." >&2; exit 1; }
n=$(grep -cE '^[A-M]\.ROOT-SERVERS\.NET\.[[:space:]]+[0-9]+[[:space:]]+A[[:space:]]' "$tmp")
[ "$n" -eq 13 ] || { echo "The download has $n instead of 13 root servers, keeping the current root.hints." >&2; exit 1; }

changed=0
if cmp -s <(grep -v '^;' "$tmp") <(grep -v '^;' "$HINTS" 2>/dev/null); then echo "root.hints unchanged."; else changed=1; echo "root.hints updated."; fi
chmod 0644 "$tmp"; chown unbound:unbound "$tmp"; mv -f "$tmp" "$HINTS"; trap - EXIT

runuser -u unbound -- /usr/sbin/unbound-anchor -a "$KEY"; rc=$?
case $rc in
  0) echo "root.key up to date." ;;
  1) echo "root.key updated."; changed=1 ;;      # exit code 1 means updated, not failed
  *) echo "unbound-anchor failed ($rc), root.key unchanged." >&2 ;;
esac
[ "$changed" -eq 0 ] || unbound-control reload_keep_cache
