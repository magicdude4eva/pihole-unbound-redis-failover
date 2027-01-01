#!/bin/bash
# Nightly image of the running SD card to a mounted network share. Optional, not installed by install.sh.
#   install -m 0755 image-backup.sh /usr/local/sbin/pihole-image-backup
#   crontab -e:  0 3 * * * /usr/local/sbin/pihole-image-backup /backup
# The image holds passwords and private keys: restrict access to the share.
# It is taken while the system runs, so test a restore once.
set -euo pipefail
DST=${1:?usage: $0 MOUNTPOINT [DAYS_TO_KEEP]}; DAYS=${2:-7}; TAG=pihole-image-backup
die() { logger -t "$TAG" -- "FAILED: $*"; echo "$TAG: $*" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "run as root"
exec 9> /run/$TAG.lock; flock -n 9 || die "the previous run is still active"
SRC=/dev/$(lsblk -no PKNAME "$(findmnt -no SOURCE /)" | head -1)
[ -b "$SRC" ] && [ "$SRC" != /dev/ ] || die "root disk not found"
timeout 20 ls "$DST/" >/dev/null 2>&1 || die "$DST not reachable"          # also triggers an automount
# Without this check a missing share would fill the SD card with its own image.
findmnt -t nfs,nfs4,cifs "$DST" >/dev/null 2>&1 || die "$DST is not a mounted network share"
img=$DST/$HOSTNAME.$(date +%Y%m%d).img
trap 'timeout 30 rm -f "$img.part"' EXIT
dd if="$SRC" of="$img.part" bs=1M conv=fsync status=none || die "copy failed, old images kept"
mv -f "$img.part" "$img"
find "$DST" -maxdepth 1 -name "$HOSTNAME.*.img" -type f -mtime +"$DAYS" -delete
logger -t "$TAG" -- "wrote $img"
