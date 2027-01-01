#!/bin/bash
# Counts available updates once a day, so the login banner doesn't have to wait for the network.
set -uo pipefail
OUT=/var/lib/pihole-stack/updates
apt-get update -qq || exit 1
pkgs=$(LC_ALL=C apt-get -s dist-upgrade | awk '/^[0-9]+ upgraded/{print $1}')
new=""
if [ -L /opt/pihole-stack/unbound/current ]; then   # self-built Unbound: apt doesn't know about new releases
  cur=$(/opt/pihole-stack/unbound/current/sbin/unbound -V | awk 'NR==1{print $2}')
  latest=$(curl -fsSLI -m 20 -o /dev/null -w '%{url_effective}' https://github.com/NLnetLabs/unbound/releases/latest | sed -n 's|.*/release-\([0-9.]*\)$|\1|p')
  [ -n "$latest" ] && dpkg --compare-versions "$latest" gt "$cur" && new=$latest
fi
stack=$(curl -fsSLI -m 20 -o /dev/null -w '%{url_effective}' https://github.com/magicdude4eva/pihole-unbound-redis-failover/releases/latest | sed -nE 's|.*/tag/v([0-9]+\.[0-9]+\.[0-9]+)$|\1|p')
[ -n "$stack" ] && dpkg --compare-versions "$stack" gt "$(cat /opt/pihole-stack/VERSION 2>/dev/null || echo 0)" || stack=""
printf 'packages=%s\nunbound=%s\nstack=%s\n' "${pkgs:-0}" "$new" "$stack" > "$OUT.tmp" && mv "$OUT.tmp" "$OUT"
