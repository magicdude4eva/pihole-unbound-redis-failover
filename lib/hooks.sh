#!/bin/bash
# Your own scripts in /etc/pihole-stack/check.d and post-update.d. Sourced by check.sh and update.sh, which run as root.
HOOKS=${PIHOLE_STACK_HOOKS:-/etc/pihole-stack}
# hooks DIR : print the scripts to run, in name order. Says why a file is skipped, so none is missed silently.
hooks() {
  local f
  for f in "$HOOKS/$1"/*; do
    [ -f "$f" ] || continue
    case "$f" in *~|*.bak*|*.disabled|*.before-*|*.dpkg-*) continue ;; esac
    if [ ! -x "$f" ]; then echo "  ! $f skipped: not executable (chmod 755)" >&2; continue; fi
    # It runs as root, so nobody else may be able to change it.
    if [ -n "$(find -L "$f" "$HOOKS/$1" -maxdepth 0 \( ! -user "$(id -u)" -o -perm /022 \) -print)" ]; then
      echo "  ! $f skipped: it and its folder must belong to root and be writable only by root" >&2; continue
    fi
    printf '%s\n' "$f"
  done
}
