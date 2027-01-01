#!/bin/bash
# pihole-stack update [--os]: OS packages, Pi-hole and a self-built Unbound, then a check.
# Pi-hole's update restarts DNS for a few seconds. Never runs by itself.
set -uo pipefail
step() { printf '\n\033[1;34m▶ %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m! %s\033[0m\n' "$*"; }
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 1; }
. "$(dirname "$(readlink -f "$0")")/hooks.sh"
case "${1:-}" in ""|--os) ;; *) echo "Usage: pihole-stack update [--os]"; exit 2 ;; esac

step "OS packages"
apt-get update -q || { warn "apt-get update failed. Nothing was upgraded."; exit 1; }
apt-get -y full-upgrade || { warn "The upgrade failed. Fix it (apt-get -f install) and run this again."; exit 1; }
apt-get --purge autoremove          # asks before it removes anything
apt-get clean

if [ "${1:-}" != --os ]; then
  step "Pi-hole"
  pihole -up || warn "pihole -up reported an error"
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
