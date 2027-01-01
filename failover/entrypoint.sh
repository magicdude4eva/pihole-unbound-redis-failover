#!/bin/bash
# Starts Valkey, then Unbound, then hands over to Pi-hole's own start script.
# If Valkey or Unbound dies later, the container stops and its restart policy brings it back.
set -u
MAINPID=$$
log() { echo "  [failover] $*"; }

install -d -o valkey -g valkey -m 0770 /run/valkey
install -d -o valkey -g valkey -m 0750 /var/lib/valkey
setpriv --reuid=valkey --regid=valkey --init-groups valkey-server /etc/valkey/valkey.conf &
VPID=$!
for _ in $(seq 1 30); do [ -S /run/valkey/valkey.sock ] && break; sleep 0.5; done
[ -S /run/valkey/valkey.sock ] || { log "Valkey did not start"; exit 1; }

install -d -o unbound -g unbound -m 0755 /var/lib/unbound
for f in root.hints root.key; do [ -s "/var/lib/unbound/$f" ] || cp "/usr/share/unbound/$f" "/var/lib/unbound/$f"; done
chown unbound:unbound /var/lib/unbound/root.hints /var/lib/unbound/root.key
unbound-checkconf /etc/unbound/unbound.conf || { log "unbound.conf is not valid"; exit 1; }
unbound -d -c /etc/unbound/unbound.conf &
UPID=$!
for _ in $(seq 1 60); do dig +short +tries=1 +time=1 @127.0.0.1 -p 5335 . NS 2>/dev/null | grep -q root-servers && break; sleep 1; done
log "$(unbound -V | head -1) (pid $UPID), Valkey (pid $VPID)"

# A dead child stays a zombie until it is reaped, so check the process state and not only the pid.
alive() { [ -r "/proc/$1/status" ] && ! grep -q '^State:[[:space:]]*Z' "/proc/$1/status"; }
( while sleep 15; do for p in "$VPID" "$UPID"; do alive "$p" || { log "pid $p died, stopping the container"; kill -TERM "$MAINPID"; exit 0; }; done; done ) &

exec /usr/bin/start.sh
