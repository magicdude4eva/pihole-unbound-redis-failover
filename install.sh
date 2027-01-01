#!/bin/bash
# Pi-hole + Unbound + Redis (Valkey) installer for Raspberry Pi OS / Debian 13 and newer.
#   curl -fsSL https://raw.githubusercontent.com/magicdude4eva/pihole-unbound-redis-failover/main/install.sh | sudo bash
#   sudo ./install.sh --help
# Everything runs from main(), so an interrupted download executes nothing.

REPO="magicdude4eva/pihole-unbound-redis-failover"
STACK_DIR=/opt/pihole-stack
CONF_DIR=/etc/pihole-stack
CONF=$CONF_DIR/stack.conf
STATE=/var/lib/pihole-stack
SETTINGS="UNBOUND_SOURCE INSTALL_LOG2RAM LOG2RAM_SIZE INSTALL_BANNER INSTALL_NTP ROUTER_DNS LAN_CIDR LOCAL_DOMAIN REBIND_ALLOW UNBOUND_THREADS"

say()  { printf '\n\033[1;34m▶ %s\033[0m\n' "$*"; }
ok()   { printf '  \033[1;32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[1;33m! %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
Usage: install.sh [options]

  --yes            no questions: use defaults, the environment or /etc/pihole-stack/stack.conf
  --dry-run        show the plan and stop, change nothing
  --build-unbound  compile the latest signed Unbound release instead of using Debian's package
  --no-log2ram     keep /var/log on disk
  --no-banner      don't install the login banner
  --no-ntp         leave time synchronisation alone
  --uninstall      put the previous configuration back (packages and Pi-hole stay installed)
  --help

Settings (environment or stack.conf), for example: sudo ROUTER_DNS=192.168.1.1 ./install.sh --yes
  UNBOUND_SOURCE   package | build
  ROUTER_DNS       router that knows your local names; empty = no conditional forwarding
  LAN_CIDR         network for reverse lookups, e.g. 192.168.1.0/24
  LOCAL_DOMAIN     local domain, e.g. home.arpa
  REBIND_ALLOW     public domains that may resolve to private addresses, e.g. "plex.direct"
  LOG2RAM_SIZE     default 256M
  UNBOUND_THREADS  default: number of CPU cores, at most 4
USAGE
}

# ---------- questions ----------
have_tty() { [ "$YES" -eq 0 ] && { : < /dev/tty; } 2>/dev/null; }
ask() {       # ask VAR "question" : Enter keeps the current value, "-" empties it
  local a; have_tty || return 0
  read -r -p "  $2 [${!1:-none}]: " a < /dev/tty || return 0
  case "$a" in "") ;; -) printf -v "$1" '%s' "" ;; *) printf -v "$1" '%s' "$a" ;; esac
}
ask_yn() {    # ask_yn VAR "question"
  local a; have_tty || return 0
  read -r -p "  $2 (yes/no) [${!1}]: " a < /dev/tty || return 0
  case "$a" in [Yy]*) printf -v "$1" yes ;; [Nn]*) printf -v "$1" no ;; esac
}
confirm() {
  local a; [ "$YES" -eq 1 ] && return 0
  have_tty || die "No terminal to ask on. Use --yes to run without questions."
  read -r -p "  $1 (yes/no): " a < /dev/tty; [[ "$a" == [Yy]* ]]
}

# ---------- files, with a way back ----------
keep_original() {   # remember what was there before the first install
  local f=$1
  grep -qxF "$f" "$STATE/files" 2>/dev/null && return 0
  if [ -e "$f" ]; then install -d "$STATE/orig$(dirname "$f")"; cp -a "$f" "$STATE/orig$f"; fi
  echo "$f" >> "$STATE/files"
}
# A service restarts only if something it reads at the start has changed. The mark is a file and is set before the change,
# so a run that stops halfway is made up for by the next one.
changed()     { [ -z "$1" ] || touch "$STATE/restart-$1"; }
restart_if_changed() { # restart_if_changed SERVICE
  if [ ! -e "$STATE/restart-$1" ] && systemctl is-active -q "$1"; then ok "settings unchanged, not restarted"; return 0; fi
  [ "$1" != valkey-server ] || changed unbound      # it would log errors for its lost connection to the cache
  systemctl restart "$1" && rm -f "$STATE/restart-$1"
}
put() {             # put SOURCE DEST [MODE] [SERVICE] : install a file, filling in @PLACEHOLDERS@. SERVICE restarts if it changed
  local src=$SRC/$1 dst=$2 mode=${3:-0644} tmp
  tmp=$(mktemp)
  sed -e "s|@THREADS@|$THREADS|g" -e "s|@SLABS@|$SLABS|g" -e "s|@MSG_CACHE@|$MSG_CACHE|g" -e "s|@RRSET_CACHE@|$RRSET_CACHE|g" "$src" > "$tmp"
  keep_original "$dst"
  # A file the user edited since the last run is kept next to the new one.
  if [ -f "$dst" ] && ! cmp -s "$tmp" "$dst" && [ -f "$STATE/last$dst" ] && ! cmp -s "$STATE/last$dst" "$dst"; then
    cp -a "$dst" "$dst.before-$STAMP"; warn "$dst had local changes, kept as $dst.before-$STAMP"
  fi
  cmp -s "$tmp" "$dst" || changed "${4:-}"
  install -d "$(dirname "$dst")" "$STATE/last$(dirname "$dst")"
  if [ -f "$dst" ]; then cat "$tmp" > "$dst"; chmod "$mode" "$dst"; else install -m "$mode" "$tmp" "$dst"; fi   # keep owner of existing files
  cp "$tmp" "$STATE/last$dst"; rm -f "$tmp"
}
put_text() {        # put_text DEST SERVICE < text : the same for a generated file
  local tmp; tmp=$(mktemp); cat > "$tmp"; keep_original "$1"
  cmp -s "$tmp" "$1" || { changed "$2"; cat "$tmp" > "$1"; }
  rm -f "$tmp"
}
displace() {        # displace FILE SERVICE : move a conflicting file away, restored by --uninstall
  [ -e "$1" ] || return 0
  keep_original "$1"; changed "$2"; rm -f "$1"; ok "moved away: $1"
}

# ---------- Pi-hole settings, with a way back ----------
to_json() { # "[ a, b ]" as printed by pihole-FTL --config -> ["a","b"]
  case "$1" in
    "["*) jq -nc --arg s "$1" '$s | sub("^\\[ *"; "") | sub(" *\\]$"; "") | if . == "" then [] else split(", ") end' ;;
    *)    printf '%s' "$1" ;;
  esac
}
ftl_get() { pihole-FTL --config "$1" 2>/dev/null; }
ftl_set() {         # ftl_set KEY VALUE
  local old; old=$(to_json "$(ftl_get "$1")")
  [ "$old" = "$2" ] && return 0
  grep -q "^$1	" "$STATE/pihole-settings" 2>/dev/null || printf '%s\t%s\n' "$1" "$old" >> "$STATE/pihole-settings"
  changed pihole-FTL
  pihole-FTL --config "$1" "$2" >/dev/null || die "Pi-hole rejected $1 = $2"
  ok "Pi-hole $1: ${old:-empty} → $2"
}

retry() {           # retry COMMAND... : up to 3 times. apt's own retries don't cover every dropped connection.
  local i; for i in 5 10; do "$@" && return 0; echo "  ! Failed, trying again in $i seconds: $1 $2" >&2; sleep "$i"; done; "$@"
}
apt_install() { DEBIAN_FRONTEND=noninteractive retry apt-get install -y -qq --no-install-recommends "$@" >/dev/null || die "apt could not install: $*"; }
installed()   { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'; }
wait_dns()    { local _; for _ in $(seq 1 "${2:-30}"); do dig @127.0.0.1 -p "$1" . NS +short +time=2 +tries=1 2>/dev/null | grep -q 'root-servers' && return 0; sleep 1; done; return 1; }

# ---------- steps ----------
fetch_source() {    # when piped from curl: get the rest of the repository
  local here; here=$(cd "$(dirname "${BASH_SOURCE[0]:-/nonexistent}")" 2>/dev/null && pwd)
  if [ -n "$here" ] && [ -f "$here/files/unbound/pihole-stack.conf" ]; then SRC=$here; return; fi
  command -v curl >/dev/null || die "curl is missing."
  SRC=$(mktemp -d); trap 'rm -rf "$SRC"' EXIT
  curl -fsSL --retry 3 --retry-all-errors -o "$SRC/src.tar.gz" "https://github.com/$REPO/archive/${REF:-main}.tar.gz" && tar -xzf "$SRC/src.tar.gz" -C "$SRC" --strip-components=1 \
    || die "Could not download $REPO (${REF:-main})."
}

preflight() {
  [ "$(id -u)" -eq 0 ] || die "Run as root (sudo)."
  [ -d /run/systemd/system ] || die "systemd is required."
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}" in debian|raspbian) ;; *) die "Only Raspberry Pi OS and Debian are supported, found: ${PRETTY_NAME:-unknown}." ;; esac
  [ "${VERSION_ID:-0}" -ge 13 ] || die "Debian 13 (trixie) or newer is required: older releases have no Valkey package and an Unbound without Redis support."
  # A hand-made Unbound in /usr/sbin would be overwritten by the package.
  if [ -x /usr/sbin/unbound ] && ! dpkg -S /usr/sbin/unbound >/dev/null 2>&1; then
    die "/usr/sbin/unbound is self-compiled, not from a package. This installer would replace it. Nothing was changed."
  fi
  if [ ! -f "$STATE/files" ] && { installed valkey-server || installed redis-server; }; then
    [ "${ALLOW_EXISTING_VALKEY:-no}" = yes ] || die "Valkey or Redis is already installed and may be used by something else. Set ALLOW_EXISTING_VALKEY=yes if this installer may replace its configuration."
  fi
  PIHOLE_PRESENT=0; command -v pihole-FTL >/dev/null && PIHOLE_PRESENT=1
  if [ "$PIHOLE_PRESENT" -eq 1 ] && ! pihole-FTL --config dns.upstreams >/dev/null 2>&1; then die "Pi-hole 6 is required. Update the existing Pi-hole first."; fi
}

load_settings() {   # environment > stack.conf > defaults
  local v; declare -A env=()
  for v in $SETTINGS; do [ -n "${!v+x}" ] && env[$v]=${!v}; done
  # shellcheck disable=SC1090
  [ -f "$CONF" ] && . "$CONF"
  for v in "${!env[@]}"; do printf -v "$v" '%s' "${env[$v]}"; done
  : "${UNBOUND_SOURCE:=package}" "${INSTALL_LOG2RAM:=yes}" "${LOG2RAM_SIZE:=256M}" "${INSTALL_BANNER:=yes}" "${INSTALL_NTP:=yes}"
  : "${ROUTER_DNS:=}" "${LAN_CIDR:=}" "${LOCAL_DOMAIN:=}" "${REBIND_ALLOW:=}" "${UNBOUND_THREADS:=}"
  [ "$OPT_BUILD" -eq 1 ]     && UNBOUND_SOURCE=build
  [ "$OPT_NOLOG2RAM" -eq 1 ] && INSTALL_LOG2RAM=no
  [ "$OPT_NOBANNER" -eq 1 ]  && INSTALL_BANNER=no
  [ "$OPT_NONTP" -eq 1 ]     && INSTALL_NTP=no
  return 0
}

questions() {
  have_tty || return 0
  say "Settings (Enter keeps the value in brackets, - empties it)"
  local gw dev
  ask UNBOUND_SOURCE "Unbound from Debian's package, or build the latest release (about 10 minutes or more on a Pi)? package/build"
  ask_yn INSTALL_LOG2RAM "Keep /var/log in RAM to spare the SD card?"
  ask_yn INSTALL_BANNER "Install the login banner?"
  ask_yn INSTALL_NTP "Use time servers by IP address, so the clock works before DNS does?"
  gw=$(ip -4 route show default | awk 'NR==1{print $3}'); dev=$(ip -4 route show default | awk 'NR==1{print $5}')
  echo "  Your router (${gw:-unknown}) may know the names of local devices. Forward local lookups there only"
  echo "  if the router answers them itself. If it sends them back to Pi-hole, the two loop."
  ask ROUTER_DNS "Router address for local names, empty for none"
  if [ -n "$ROUTER_DNS" ]; then
    [ -n "$LAN_CIDR" ] || LAN_CIDR=$(ip -4 route show dev "${dev:-lo}" scope link | awk 'NR==1{print $1}')
    [ -n "$LOCAL_DOMAIN" ] || LOCAL_DOMAIN=home.arpa
    ask LAN_CIDR "Local network"; ask LOCAL_DOMAIN "Local domain"
  fi
  ask REBIND_ALLOW "Public domains that may point to private addresses (e.g. plex.direct)"
}

validate() {
  local d ip='^([0-9]{1,3}\.){3}[0-9]{1,3}$' name='^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'
  [[ "$UNBOUND_SOURCE" =~ ^(package|build)$ ]] || die "UNBOUND_SOURCE must be package or build."
  [[ "$LOG2RAM_SIZE" =~ ^[0-9]+M$ ]] || die "LOG2RAM_SIZE must look like 256M."
  [ -z "$UNBOUND_THREADS" ] || [[ "$UNBOUND_THREADS" =~ ^[1-9][0-9]?$ ]] || die "UNBOUND_THREADS must be a number."
  if [ -n "$ROUTER_DNS" ]; then
    [[ "$ROUTER_DNS" =~ $ip ]] || die "ROUTER_DNS must be an IPv4 address."
    [[ "$LAN_CIDR" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/(8|16|24)$ ]] || die "LAN_CIDR must be an IPv4 network with /8, /16 or /24."
    [[ "$LOCAL_DOMAIN" =~ $name ]] || die "LOCAL_DOMAIN is not a valid domain."
  fi
  for d in $REBIND_ALLOW; do [[ "$d" =~ $name ]] || die "REBIND_ALLOW: '$d' is not a valid domain."; done
  THREADS=${UNBOUND_THREADS:-$(nproc)}; [ -n "$UNBOUND_THREADS" ] || [ "$THREADS" -le 4 ] || THREADS=4
  SLABS=1; while [ "$SLABS" -lt "$THREADS" ]; do SLABS=$((SLABS * 2)); done
  if [ "$(awk '/^MemTotal/{print $2}' /proc/meminfo)" -ge 1500000 ]; then MSG_CACHE=64m; RRSET_CACHE=128m; else MSG_CACHE=16m; RRSET_CACHE=32m; fi
}

plan() {
  say "Plan"
  if [ "$PIHOLE_PRESENT" -eq 1 ]; then echo "  Pi-hole:   already installed, only its settings change"; else echo "  Pi-hole:   install with the official installer"; fi
  echo "  Unbound:   $UNBOUND_SOURCE, 127.0.0.1:5335, $THREADS thread(s), cache $MSG_CACHE/$RRSET_CACHE"
  echo "  Valkey:    64 MB second-level cache on a Unix socket"
  echo "  log2ram:   $INSTALL_LOG2RAM ($LOG2RAM_SIZE)    banner: $INSTALL_BANNER    time servers: $INSTALL_NTP"
  if [ -n "$ROUTER_DNS" ]; then echo "  Local DNS: $LOCAL_DOMAIN and $LAN_CIDR via $ROUTER_DNS"; else echo "  Local DNS: not forwarded"; fi
  echo "  May resolve to private addresses: ${REBIND_ALLOW:-none}"
}

save_settings() {
  install -d -m 0755 "$CONF_DIR" "$CONF_DIR/check.d" "$CONF_DIR/post-update.d" "$STATE"
  { echo "# Settings of pihole-stack. Run the installer again to apply changes."; local v; for v in $SETTINGS; do printf '%s=%q\n' "$v" "${!v}"; done; } > "$CONF"
  install -d "$STACK_DIR"
  if [ "$SRC" != "$STACK_DIR" ]; then
    rm -rf "${STACK_DIR:?}/lib" "$STACK_DIR/files" "$STACK_DIR/keys"
    cp -r "$SRC/lib" "$SRC/files" "$SRC/keys" "$SRC/install.sh" "$SRC/VERSION" "$STACK_DIR/"
    chown -R root:root "$STACK_DIR/lib" "$STACK_DIR/files" "$STACK_DIR/keys" "$STACK_DIR/install.sh" "$STACK_DIR/VERSION"
  fi
  chmod 0755 "$STACK_DIR/install.sh" "$STACK_DIR"/lib/*.sh
  put files/etc/pihole-stack /usr/local/sbin/pihole-stack 0755
  # The list of DNS tests is yours to edit, so it is only created once.
  [ -f "$CONF_DIR/dns-tests.conf" ] || install -m 0644 "$SRC/files/etc/dns-tests.conf" "$CONF_DIR/dns-tests.conf"
}

step_packages() {
  say "Packages"
  retry apt-get update -qq || die "apt-get update failed."
  apt_install ca-certificates curl jq bind9-dnsutils iproute2 logrotate dns-root-data
  # Masked while installing: Debian starts Unbound on port 53, which belongs to Pi-hole.
  installed unbound || systemctl mask unbound.service >/dev/null 2>&1
  apt_install valkey-server valkey-tools unbound
  systemctl unmask unbound.service >/dev/null 2>&1
  /usr/sbin/unbound -V | grep -q -- '--with-libhiredis' || [ "$UNBOUND_SOURCE" = build ] \
    || die "Debian's Unbound has no Redis support here. Use --build-unbound."
  if systemctl cat unbound-resolvconf.service >/dev/null 2>&1; then systemctl disable --now unbound-resolvconf.service >/dev/null 2>&1; fi
  ok "$(/usr/sbin/unbound -V | head -1) (package), $(valkey-server --version | cut -d' ' -f1-3)"
}

step_kernel_time() {
  say "Kernel and time"
  put files/etc/sysctl.conf /etc/sysctl.d/97-pihole-stack.conf 0644 unbound   # it asks for its socket buffers at the start
  sysctl -q -p /etc/sysctl.d/97-pihole-stack.conf || warn "some sysctl values were refused (normal in a container)"
  ok "socket buffers, TCP Fast Open and memory overcommit"
  if [ "$INSTALL_NTP" = yes ]; then
    if [ -f /usr/lib/systemd/system/systemd-timesyncd.service ]; then
      put files/etc/timesyncd.conf /etc/systemd/timesyncd.conf.d/pihole-stack.conf
      systemctl restart systemd-timesyncd 2>/dev/null || warn "systemd-timesyncd did not restart"
      ok "time servers by IP address"
    else INSTALL_NTP=no; warn "systemd-timesyncd is not used here, time settings left alone"; fi
  fi
}

step_valkey() {
  say "Valkey"
  put files/valkey/valkey.conf /etc/valkey/valkey.conf 0640 valkey-server
  chown valkey:valkey /etc/valkey/valkey.conf
  id -nG unbound | grep -cw valkey >/dev/null || { changed unbound; usermod -aG valkey unbound; }
  systemctl enable -q valkey-server; restart_if_changed valkey-server || die "Valkey did not start: journalctl -u valkey-server"
  [ "$(valkey-cli -s /run/valkey/valkey.sock ping 2>/dev/null)" = PONG ] || die "Valkey does not answer on its socket."
  ok "answering on /run/valkey/valkey.sock, no TCP port"
}

step_unbound() {
  say "Unbound"
  local f d
  for f in /etc/unbound/unbound.conf.d/*.conf; do   # Debian's defaults and other Pi-hole guides define the same options
    case "$f" in */pihole-stack*.conf) continue ;; */root-auto-trust-anchor-file.conf|*/remote-control.conf) displace "$f" unbound; continue ;; esac
    if grep -qE '^[[:space:]]*(port|interface|module-config|auto-trust-anchor-file):|^[[:space:]]*name:[[:space:]]*"?\."?[[:space:]]*$' "$f" 2>/dev/null; then displace "$f" unbound; fi
  done
  put files/unbound/pihole-stack.conf /etc/unbound/unbound.conf.d/pihole-stack.conf 0644 unbound
  put files/unbound/localroot.conf /etc/unbound/unbound.conf.d/pihole-stack-localroot.conf 0644 unbound
  { echo "# Written by pihole-stack from REBIND_ALLOW and LOCAL_DOMAIN. These names may resolve to private addresses."
    echo "server:"; for d in $REBIND_ALLOW $LOCAL_DOMAIN; do echo "    private-domain: \"$d\""; done; } | put_text /etc/unbound/unbound.conf.d/pihole-stack-allow.conf unbound
  put files/unbound/valkey.conf /etc/systemd/system/unbound.service.d/pihole-stack.conf 0644 unbound
  put files/unbound/logrotate /etc/logrotate.d/pihole-stack-unbound
  install -d -o unbound -g unbound -m 0755 /var/log/unbound /var/lib/unbound
  [ -s /var/lib/unbound/root.key ]   || install -o unbound -g unbound -m 0644 /usr/share/dns/root.key /var/lib/unbound/root.key
  [ -s /var/lib/unbound/root.hints ] || install -o unbound -g unbound -m 0644 /usr/share/dns/root.hints /var/lib/unbound/root.hints
  if [ -f /etc/apparmor.d/usr.sbin.unbound ]; then
    put files/unbound/apparmor /etc/apparmor.d/local/usr.sbin.unbound 0644 unbound
    if command -v aa-enabled >/dev/null && aa-enabled -q 2>/dev/null; then apparmor_parser -r /etc/apparmor.d/usr.sbin.unbound || warn "AppArmor profile not reloaded"; fi
  fi
  /usr/sbin/unbound-checkconf /etc/unbound/unbound.conf >/dev/null || die "Unbound rejects the configuration (see above)."
  systemctl daemon-reload; systemctl enable -q unbound
  restart_if_changed unbound || die "Unbound did not start: journalctl -u unbound"
  wait_dns 5335 || die "Unbound does not resolve. Is outgoing port 53 (UDP and TCP) blocked? See /var/log/unbound/unbound.log"
  ok "resolving on 127.0.0.1:5335"
  if [ "$UNBOUND_SOURCE" = build ]; then "$STACK_DIR/lib/build-unbound.sh" --yes --force || die "Unbound build failed. The packaged version keeps running."
  elif [ -L /opt/pihole-stack/unbound/current ]; then "$STACK_DIR/lib/build-unbound.sh" --remove; fi
  put files/systemd/pihole-stack-roothints.service /etc/systemd/system/pihole-stack-roothints.service
  put files/systemd/pihole-stack-roothints.timer /etc/systemd/system/pihole-stack-roothints.timer
  systemctl daemon-reload; systemctl enable -q --now pihole-stack-roothints.timer
  ok "monthly refresh of the root hints and trust anchor"
}

loop_guard() {      # devices ask for _dns-sd._udp.<network address, reversed>, which depends on their own netmask
  local a b c len i; IFS=./ read -r a b c _ len <<<"$LAN_CIDR"
  echo "local=/_dns-sd._udp.$LOCAL_DOMAIN/"
  case "$len" in
    24) echo "local=/_dns-sd._udp.$c.$b.$a.in-addr.arpa/"; echo "local=/_dns-sd._udp.0.$c.$b.$a.in-addr.arpa/" ;;
    8)  echo "local=/_dns-sd._udp.0.0.0.$a.in-addr.arpa/"     # devices with a /8 netmask
        b=$(cut -d. -f2 <<<"$ROUTER_DNS") ;;&                  # all of its 65536 /24 networks are too many: take the router's /16
    8|16) for i in $(seq 0 255); do echo "local=/_dns-sd._udp.0.$i.$b.$a.in-addr.arpa/"; done ;;
  esac
}

step_pihole() {
  say "Pi-hole"
  local pw rev
  if [ "$PIHOLE_PRESENT" -eq 0 ]; then
    # Pi-hole's unattended mode needs an existing pihole.toml; the upstream is then right from the start.
    install -d -m 0755 /etc/pihole
    [ -f /etc/pihole/pihole.toml ] || printf '[dns]\n  upstreams = [ "127.0.0.1#5335" ]\n' > /etc/pihole/pihole.toml
    local script; script=$(mktemp)
    curl -fsSL --retry 3 --retry-all-errors -o "$script" https://install.pi-hole.net || die "Could not download the Pi-hole installer."
    bash "$script" --unattended || die "The Pi-hole installer failed (output above)."
    rm -f "$script"
    # The unattended mode sets no password, which would leave the web interface open.
    if [ -z "$(ftl_get webserver.api.pwhash)" ]; then
      pw=$(head -c 200 /dev/urandom | tr -dc 'A-Za-z0-9' | head -c 16)
      pihole setpassword "$pw" >/dev/null || die "Could not set a web password. Set one now: pihole setpassword"
      NEW_PASSWORD=$pw
    fi
    ftl_set database.maxDBdays 14
  fi
  put files/dnsmasq/pihole-stack.conf /etc/dnsmasq.d/90-pihole-stack.conf 0644 pihole-FTL
  local guard=/etc/dnsmasq.d/91-pihole-stack-loopguard.conf
  if [ -n "$ROUTER_DNS" ]; then
    { echo "# Written by pihole-stack. Answers service-discovery lookups here instead of sending them to the router."
      echo "# If the router sends unknown local names back to Pi-hole, these lookups loop and fill the log."
      loop_guard; } | put_text "$guard" pihole-FTL
    rev=$(jq -nc --arg r "true,$LAN_CIDR,$ROUTER_DNS,$LOCAL_DOMAIN" '[$r]')
    ftl_set dns.revServers "$rev"; ftl_set dns.domain.name "$LOCAL_DOMAIN"
  elif [ -e "$guard" ]; then changed pihole-FTL; rm -f "$guard"; fi
  ftl_set misc.etc_dnsmasq_d true
  ftl_set dns.upstreams '["127.0.0.1#5335"]'
  ftl_set dns.dnssec false              # Unbound validates; proxy-dnssec passes the result on
  ftl_set dns.EDNS0ECS false
  ftl_set database.DBinterval 300
  if [ "$INSTALL_NTP" = yes ]; then ftl_set ntp.ipv4.active false; ftl_set ntp.ipv6.active false; ftl_set ntp.sync.active false; fi
  pihole-FTL dnsmasq-test >/dev/null 2>&1 || die "dnsmasq rejects the configuration: run pihole-FTL dnsmasq-test. Pi-hole was not restarted."
  restart_if_changed pihole-FTL || die "Pi-hole did not start: journalctl -u pihole-FTL"
  wait_dns 53 60 || die "Pi-hole does not answer on port 53."
  ok "answering on port 53 through Unbound"
  if [ "$PIHOLE_PRESENT" -eq 0 ] && [ "$(pihole-FTL sqlite3 /etc/pihole/gravity.db 'SELECT COUNT(*) FROM adlist' 2>/dev/null)" = 0 ]; then
    pihole-FTL sqlite3 /etc/pihole/gravity.db "INSERT INTO adlist (address, comment) VALUES ('https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts', 'Pi-hole default list');" \
      && pihole -g >/dev/null && ok "default blocklist loaded"
  fi
}

step_banner() {
  put files/systemd/pihole-stack-updates.service /etc/systemd/system/pihole-stack-updates.service
  put files/systemd/pihole-stack-updates.timer /etc/systemd/system/pihole-stack-updates.timer
  systemctl daemon-reload
  if [ "$INSTALL_BANNER" = yes ]; then
    say "Login banner"
    put files/motd/15-pihole-stack /etc/update-motd.d/15-pihole-stack 0755
    systemctl enable -q --now pihole-stack-updates.timer
    "$STACK_DIR/lib/count-updates.sh" || warn "could not count updates"
    ok "shown at the next login; updates are counted daily at 20:00"
  else
    systemctl disable -q --now pihole-stack-updates.timer 2>/dev/null; rm -f /etc/update-motd.d/15-pihole-stack
  fi
}

step_log2ram() {
  [ "$INSTALL_LOG2RAM" = yes ] || return 0
  say "log2ram"
  local arch; arch=$(dpkg --print-architecture)
  if ! installed log2ram; then
    [ "$(du -sm /var/log | cut -f1)" -lt "$(( ${LOG2RAM_SIZE%M} * 8 / 10 ))" ] \
      || { warn "/var/log is too large for $LOG2RAM_SIZE. Clean it up or raise LOG2RAM_SIZE, then run again. log2ram skipped."; return 0; }
    curl -fsSL --retry 3 --retry-all-errors https://azlux.fr/repo.gpg -o /usr/share/keyrings/azlux-archive-keyring.gpg || { warn "log2ram repository not reachable, skipped"; return 0; }
    keep_original /etc/apt/sources.list.d/azlux.list
    echo "deb [arch=$arch signed-by=/usr/share/keyrings/azlux-archive-keyring.gpg] http://packages.azlux.fr/debian/ ${VERSION_CODENAME:-stable} main" > /etc/apt/sources.list.d/azlux.list
    if ! { retry apt-get update -qq && DEBIAN_FRONTEND=noninteractive retry apt-get install -y -qq log2ram >/dev/null; }; then
      rm -f /etc/apt/sources.list.d/azlux.list; apt-get update -qq; warn "log2ram could not be installed, skipped"; return 0
    fi
  fi
  keep_original /etc/log2ram.conf
  sed -i -e "s/^SIZE=.*/SIZE=$LOG2RAM_SIZE/" -e 's/^MAIL=.*/MAIL=false/' /etc/log2ram.conf
  put files/etc/journald.conf /etc/systemd/journald.conf.d/pihole-stack.conf
  if findmnt -n /var/log | grep -q log2ram; then ok "active"; else ok "active after the next reboot ($LOG2RAM_SIZE)"; REBOOT=1; fi
}

uninstall() {
  [ -f "$STATE/files" ] || die "No installation by this script found."
  say "Uninstall"
  confirm "Put the configuration back to how it was before pihole-stack?" || die "Stopped, nothing changed."
  local k v f
  systemctl disable -q --now pihole-stack-roothints.timer pihole-stack-updates.timer 2>/dev/null
  if [ -f "$STATE/pihole-settings" ] && command -v pihole-FTL >/dev/null; then
    while IFS=$'\t' read -r k v; do
      # Without Unbound an empty or local upstream would leave the network without DNS.
      if [ "$k" = dns.upstreams ] && { [ "$v" = '[]' ] || [[ "$v" == *127.0.0.1#5335* ]]; }; then v='["9.9.9.9","149.112.112.112"]'; fi
      pihole-FTL --config "$k" "$v" >/dev/null && ok "Pi-hole $k → ${v:-empty}" || warn "Pi-hole $k could not be reset, please check it"
    done < "$STATE/pihole-settings"
  fi
  if command -v pihole-FTL >/dev/null && [[ "$(ftl_get dns.upstreams)" == *"127.0.0.1#5335"* ]]; then
    pihole-FTL --config dns.upstreams '["9.9.9.9","149.112.112.112"]' >/dev/null; warn "Pi-hole now uses Quad9 as upstream. Change it in the web interface if you like."
  fi
  systemctl disable -q --now unbound valkey-server 2>/dev/null
  while read -r f; do
    [ -n "$f" ] || continue
    rm -f "$f"; [ -e "$STATE/orig$f" ] && cp -a "$STATE/orig$f" "$f"
  done < "$STATE/files"
  rm -f /usr/local/sbin/unbound /usr/local/sbin/unbound-{control,checkconf,anchor}
  systemctl daemon-reload
  if command -v pihole-FTL >/dev/null; then
    systemctl restart pihole-FTL
    if wait_dns 53 60; then ok "Pi-hole answers"; else warn "Pi-hole does not answer yet. Check: dig @127.0.0.1 example.com, and its upstream servers"; fi
  fi
  rm -rf "$STACK_DIR" "$STATE"
  ok "Done. Unbound and Valkey are stopped but still installed: apt purge unbound valkey-server log2ram"
  ok "Your settings are still in $CONF_DIR"
}

main() {
  set -uo pipefail
  YES=0 DRY=0 UNINSTALL=0 OPT_BUILD=0 OPT_NOLOG2RAM=0 OPT_NOBANNER=0 OPT_NONTP=0 REBOOT=0 NEW_PASSWORD="" STAMP=$(date +%Y%m%d-%H%M%S)
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes|-y) YES=1 ;; --dry-run) DRY=1 ;; --build-unbound) OPT_BUILD=1 ;; --no-log2ram) OPT_NOLOG2RAM=1 ;;
      --no-banner) OPT_NOBANNER=1 ;; --no-ntp) OPT_NONTP=1 ;; --uninstall) UNINSTALL=1 ;; --help|-h) usage; exit 0 ;;
      *) usage; die "Unknown option: $1" ;;
    esac; shift
  done
  export LC_ALL=C.UTF-8 PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  [ "$(id -u)" -eq 0 ] || die "Run as root (sudo)."
  if [ "$UNINSTALL" -eq 1 ]; then uninstall; exit 0; fi
  preflight; load_settings; questions; validate; plan
  [ "$DRY" -eq 1 ] && { echo; echo "Dry run: nothing was changed."; exit 0; }
  confirm "Go ahead?" || die "Stopped, nothing changed."
  fetch_source; save_settings
  step_packages; step_kernel_time; step_valkey; step_unbound; step_pihole; step_banner; step_log2ram
  save_settings
  say "Check"
  "$STACK_DIR/lib/check.sh"; local rc=$?
  say "Finished"
  echo "  Web interface: http://$(hostname -I | awk '{print $1}')/admin"
  [ -n "$NEW_PASSWORD" ] && echo "  Web password:  $NEW_PASSWORD   (shown only now; change it with: sudo pihole setpassword)"
  echo "  Commands:      sudo pihole-stack check | update | roothints | build-unbound | uninstall"
  echo "  Next:          give this machine a fixed address and hand it out as DNS server in your router's DHCP settings."
  [ "$REBOOT" -eq 1 ] && echo "  Reboot once to activate log2ram, then run: sudo pihole-stack check"
  return $rc
}

main "$@"
