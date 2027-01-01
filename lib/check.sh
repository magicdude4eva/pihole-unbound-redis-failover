#!/bin/bash
# pihole-stack check: after the installation, an update or a reboot. Exit code 1 if something is wrong.
set -uo pipefail
SOCK=/run/valkey/valkey.sock
LOG=/var/log/unbound/unbound.log
TESTS=/etc/pihole-stack/dns-tests.conf
fails=0
good() { printf '  \033[1;32m✓\033[0m %s\n' "$*"; }
bad()  { printf '  \033[1;31m✗ %s\033[0m\n' "$*"; fails=$((fails + 1)); }
test_() { local text=$1; shift; if "$@" >/dev/null 2>&1; then good "$text"; else bad "$text"; fi; }
[ "$(id -u)" -eq 0 ] || { echo "Run as root." >&2; exit 2; }
. "$(dirname "$(readlink -f "$0")")/hooks.sh"

for s in valkey-server unbound pihole-FTL; do test_ "$s is running and starts at boot" sh -c "systemctl is-active -q $s && systemctl is-enabled -q $s"; done

keys=$(valkey-cli -s "$SOCK" dbsize 2>/dev/null)
if [[ "$keys" =~ ^[0-9]+$ ]]; then good "Valkey answers, $keys records"; else bad "Valkey does not answer on $SOCK"; fi
# A name asked for the first time must add a record to Valkey: proof that Unbound really uses it.
before=$(valkey-cli -s "$SOCK" info stats 2>/dev/null | tr -d '\r' | awk -F: '/^total_commands_processed/{print $2}')
dig @127.0.0.1 -p 5335 "pihole-stack-$RANDOM$RANDOM.example.com" +time=5 +tries=1 >/dev/null 2>&1; sleep 1
after=$(valkey-cli -s "$SOCK" info stats 2>/dev/null | tr -d '\r' | awk -F: '/^total_commands_processed/{print $2}')
# Two commands are our own INFO calls at most; Unbound adds a read and a write.
if [ "$(( ${after:-0} - ${before:-0} ))" -ge 3 ]; then good "Unbound uses Valkey as cache"; else bad "Unbound does not use Valkey (see $LOG)"; fi

sig() { dig @127.0.0.1 -p "$1" "$2" +time=5 +tries=2 | sed -n 's/.*status: \([A-Z]*\).*/\1/p' | head -1; }
test_ "Unbound resolves" test "$(sig 5335 example.com)" = NOERROR
test_ "DNSSEC: valid signature accepted"  test "$(sig 5335 sigok.verteiltesysteme.net)" = NOERROR
test_ "DNSSEC: broken signature refused"  test "$(sig 5335 sigfail.verteiltesysteme.net)" = SERVFAIL
test_ "DNSSEC: refused through Pi-hole too" test "$(sig 53 sigfail.verteiltesysteme.net)" = SERVFAIL
if [[ "$(pihole-FTL --config dns.upstreams 2>/dev/null)" == *"127.0.0.1#5335"* ]]; then good "Pi-hole asks Unbound"; else bad "Pi-hole's upstream is not 127.0.0.1#5335"; fi
if ss -Hlntu 'sport = :5335' | awk '{print $5}' | grep -qv '^127\.0\.0\.1:'; then bad "Unbound is reachable from the network"; else good "Unbound listens on localhost only"; fi

# Blocking: take names from the loaded lists, so this works with any blocklist.
if [ "$(pihole-FTL --config dns.blocking.active 2>/dev/null)" = true ]; then
  hit=""
  for d in $(pihole-FTL sqlite3 -readonly /etc/pihole/gravity.db "SELECT domain FROM gravity WHERE domain NOT LIKE '%|%' AND domain LIKE '%.%' AND domain NOT LIKE '%local%' LIMIT 5;" 2>/dev/null) \
           $(pihole-FTL sqlite3 -readonly /etc/pihole/gravity.db "SELECT substr(domain,3,length(domain)-3) FROM gravity WHERE domain LIKE '||%^' LIMIT 5;" 2>/dev/null); do
    [ "$(dig @127.0.0.1 "$d" +short +time=3 | head -1)" = 0.0.0.0 ] && { hit=$d; break; }
  done
  if [ -n "$hit" ]; then good "Blocking works ($hit)"; else bad "No blocked name found: are the blocklists loaded? (pihole -g)"; fi
else printf '  ! Blocking is switched off\n'; fi

if [ -f "$LOG" ]; then
  # only what was logged since Unbound's last start
  if awk '/start of service/{n=0; next} /redis.*(fail|error)|could not connect/{n++} END{exit n?0:1}' "$LOG"; then bad "cache errors in $LOG since the last start"; else good "no cache errors logged"; fi
fi
if [ -f /etc/log2ram.conf ]; then
  if findmnt -n /var/log | grep -q log2ram; then good "/var/log is in RAM, $(df -h --output=pcent /var/log | tail -1 | tr -d ' ') used"; else printf '  ! log2ram is installed but not active yet (reboot)\n'; fi
fi

if [ -f "$TESTS" ]; then
  n=0 diffs=0
  while read -r type name status answer; do
    case "$type" in ""|"#"*) continue ;; esac
    n=$((n + 1))
    if [ "$type" = PTR ]; then out=$(dig @127.0.0.1 -x "$name" +time=5 +tries=2); else out=$(dig @127.0.0.1 "$name" "$type" +time=5 +tries=2); fi
    got=$(sed -n 's/.*status: \([A-Z]*\).*/\1/p' <<<"$out" | head -1)
    answers=$(awk '/^;; ANSWER/{f=1;next} /^$/{f=0} f{$1=$2=$3=$4=""; sub(/^ +/,""); print}' <<<"$out")
    match=1; [ -z "$answer" ] || { match=0; while read -r l; do # shellcheck disable=SC2053
      [ -n "$l" ] && [[ "$l" == $answer ]] && match=1; done <<<"$answers"; }
    if [ "$got" != "$status" ] || [ "$match" -eq 0 ]; then diffs=$((diffs + 1)); bad "$type $name: expected $status ${answer:-}, got ${got:-no answer} $(tr '\n' ' ' <<<"$answers")"; fi
  done < "$TESTS"
  [ "$diffs" -eq 0 ] && good "$n names from dns-tests.conf answer as expected"
fi

# Your own checks: exit code 0 is a pass. The output is shown only if one fails.
while read -r h; do
  [ -n "$h" ] || continue
  if out=$("$h" 2>&1 </dev/null); then good "${h##*/}"; else bad "${h##*/} (exit code $?)"; [ -z "$out" ] || sed 's/^/      /' <<<"$out"; fi
done <<<"$(hooks check.d)"

echo
if [ "$fails" -eq 0 ]; then echo "All checks passed."; else echo "$fails check(s) failed."; exit 1; fi
