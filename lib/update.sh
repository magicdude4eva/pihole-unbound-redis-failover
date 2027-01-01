#!/bin/bash
# pihole-stack update [--os|--major]: OS packages, Pi-hole and a self-built Unbound, then a check.
# Pi-hole's update restarts DNS for a few seconds. Never runs by itself.
# A new major version of Pi-hole is only installed after a yes, or with --major.
set -uo pipefail
step() { printf '\n\033[1;34m▶ %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m! %s\033[0m\n' "$*"; }
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }
. "$(dirname "$(readlink -f "$0")")/hooks.sh"
case "${1:-}" in ""|--os|--major) ;; *) echo "Usage: pihole-stack update [--os|--major]"; exit 2 ;; esac

# pihole -up always goes to the newest release, also across major versions (6 to 7), and there is no easy way back.
# Succeeds if it may run. Parts on another branch (a beta, for example) are left to whoever chose the branch.
pihole_may_update() {
  local part name repo have latest branch newer="" a=""
  for part in CORE:pi-hole WEB:web FTL:FTL; do
    name=${part%:*}; repo=${part#*:}
    branch=$(sed -n "s/^${name}_BRANCH=//p" /etc/pihole/versions 2>/dev/null)
    have=$(sed -n "s/^${name}_VERSION=v\([0-9]*\)\..*/\1/p" /etc/pihole/versions 2>/dev/null)
    [ "${branch:-master}" = master ] && [ -n "$have" ] || continue
    latest=$(curl -fsSLI -m 20 --retry 2 -o /dev/null -w '%{url_effective}' "https://github.com/pi-hole/$repo/releases/latest" 2>/dev/null | sed -nE 's|.*/tag/v([0-9]+(\.[0-9]+)+)$|\1|p')
    if [ -z "$latest" ]; then warn "Could not check Pi-hole's latest version, so Pi-hole was not updated. Try again later."; return 1; fi
    [ "${latest%%.*}" -le "$have" ] || newer="$newer $repo v$latest"
  done
  [ -n "$newer" ] || return 0
  warn "This would be a new major version of Pi-hole:$newer"
  echo "  Read its release notes first: https://github.com/pi-hole/pi-hole/releases"
  echo "  Keep a Teleporter export (Settings > Teleporter): going back is not a simple downgrade."
  echo "  A failover Pi-hole has to move too, and your post-update.d steps may start that."
  # Without a terminal (cron, a script) the answer is no.
  if (: < /dev/tty) 2>/dev/null; then read -r -p "Update Pi-hole to the new major version now? (yes/no) " a < /dev/tty || echo; fi
  [[ "$a" == [Yy]* ]] && return 0
  warn "Pi-hole was not updated. That includes smaller fixes of the old version: pihole -up can't install only those."
  return 1
}

step "OS packages"
apt-get update -q || { warn "apt-get update failed. Nothing was upgraded."; exit 1; }
apt-get -y full-upgrade || { warn "The upgrade failed. Fix it (apt-get -f install) and run this again."; exit 1; }
apt-get --purge autoremove          # asks before it removes anything
apt-get clean

if [ "${1:-}" != --os ]; then
  step "Pi-hole"
  if [ "${1:-}" = --major ] || pihole_may_update; then pihole -up || warn "pihole -up reported an error"; fi
  if [ -L /opt/pihole-stack/unbound/current ]; then step "Unbound"; /opt/pihole-stack/lib/build-unbound.sh || warn "Unbound was not updated"; fi
fi
# Raspberry Pi bootloader: report only. Kernel and firmware come from apt; rpi-update is for testing and not used.
if command -v rpi-eeprom-update >/dev/null; then step "Bootloader"; rpi-eeprom-update || true; fi

step "Check"
/opt/pihole-stack/lib/check.sh; rc=$?
/opt/pihole-stack/lib/count-updates.sh || true

# Your own steps, for example telling a failover to update. Never after a failed check.
if [ "$rc" -ne 0 ]; then
  [ -z "$(hooks post-update.d 2>/dev/null)" ] || warn "The check failed, so the scripts in $HOOKS/post-update.d did not run."
else
  export PIHOLE_STACK_UPDATE=full; [ "${1:-}" = --os ] && PIHOLE_STACK_UPDATE=os
  while read -r h <&3; do
    [ -n "$h" ] || continue
    step "${h##*/}"; "$h" 3<&- || { warn "${h##*/} failed (exit code $?)"; rc=1; }
  done 3<<<"$(hooks post-update.d)"
fi
[ -f /run/reboot-required ] && warn "Reboot required: $(tr '\n' ' ' < /run/reboot-required.pkgs 2>/dev/null)"
exit $rc
