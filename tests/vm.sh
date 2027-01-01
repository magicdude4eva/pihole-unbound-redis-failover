#!/bin/bash
# Installs on a real Debian 13 VM (QEMU/KVM), reboots, checks, runs the installer again and uninstalls.
#   vm.sh install   install, reboot, second run, uninstall
#   vm.sh build     self-built Unbound and back to the package
# Used by GitHub Actions. Needs: qemu-system-x86, qemu-utils, cloud-image-utils, /dev/kvm
set -euo pipefail
PART=${1:-install}; cd "$(dirname "$0")/.."; W=$(mktemp -d)
IMG=https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2
curl -fsSL -o "$W/base.qcow2" "$IMG"
qemu-img create -q -f qcow2 -F qcow2 -b "$W/base.qcow2" "$W/disk.qcow2" 12G
ssh-keygen -q -t ed25519 -N '' -f "$W/key"
printf '#cloud-config\ndisable_root: false\nusers:\n  - name: root\n    ssh_authorized_keys: ["%s"]\n' "$(cat "$W/key.pub")" > "$W/user"
cloud-localds "$W/seed.iso" "$W/user"
qemu-system-x86_64 -enable-kvm -cpu host -m 2048 -smp 2 -nographic -drive file="$W/disk.qcow2",if=virtio -drive file="$W/seed.iso",if=virtio,format=raw \
  -nic user,model=virtio,hostfwd=tcp:127.0.0.1:2222-:22 > "$W/console.log" 2>&1 &
trap 'kill %1 2>/dev/null || true' EXIT
vm() { ssh -q -i "$W/key" -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 root@127.0.0.1 "set -e; $*"; }
up() { for _ in $(seq 1 60); do vm true 2>/dev/null && return; sleep 3; done; tail -50 "$W/console.log"; exit 1; }
t() { echo; echo "===== $*"; }

up; vm 'cloud-init status --wait >/dev/null || true; apt-get update -qq; apt-get install -y -qq curl >/dev/null'
git archive HEAD | vm 'mkdir -p /root/repo && tar -x -C /root/repo'
t "dry run changes nothing"; vm 'cd /root/repo && ./install.sh --yes --dry-run && test ! -e /etc/pihole-stack && test ! -e /var/lib/pihole-stack'
t "install"; vm 'cd /root/repo && ROUTER_DNS=10.0.2.3 LAN_CIDR=10.0.2.0/24 LOCAL_DOMAIN=home.arpa REBIND_ALLOW=plex.direct ./install.sh --yes'
if [ "$PART" = build ]; then
  # Debian may be behind when this runs, then a build is right
  t "no build if Debian is current"; vm 'pihole-stack build-unbound --yes | tee /tmp/o; if readlink -f /proc/$(pidof unbound)/exe | grep -qx /usr/sbin/unbound; then grep "Nothing to build" /tmp/o; else pihole-stack build-unbound --remove; fi'
  t "build Unbound"; vm 'pihole-stack build-unbound --yes --force && pihole-stack check && unbound -V | head -1 && readlink -f /proc/$(pidof unbound)/exe'
  t "back to the package"; vm 'pihole-stack build-unbound --remove && readlink -f /proc/$(pidof unbound)/exe | grep -x /usr/sbin/unbound'
  echo; echo "VM test passed."; exit 0
fi
t "AppArmor is active for Unbound"; vm 'aa-enabled; grep unbound /proc/$(pidof unbound)/attr/current; if journalctl -b -k --no-pager | grep -i "apparmor=\"DENIED\".*unbound" | grep -v net_admin; then exit 1; fi'
# net_admin: Unbound first tries to force its buffer size, then asks normally. Did it get the 4 MB?
vm '! grep -iE "(rcvbuf|sndbuf).*not granted" /var/log/unbound/unbound.log'
t "web interface needs a password"; vm 'test "$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1/api/stats/upstreams)" = 401'
t "reboot"; vm 'systemctl reboot' || true; sleep 15; up; sleep 20
vm 'pihole-stack check'; vm 'findmnt /var/log | grep log2ram'
t "banner"; vm '/etc/update-motd.d/15-pihole-stack'
t "timers"; vm 'systemctl list-timers --no-pager | grep pihole-stack; systemctl start pihole-stack-roothints.service; test -z "$(systemctl --failed --plain --no-legend)"; logrotate -f /etc/logrotate.d/pihole-stack-unbound; sleep 1; test -s /var/log/unbound/unbound.log.1; unbound-control status | head -2'
t "a failing check is noticed"; vm 'echo "A cloudflare.com NOERROR 1.2.3.4" >> /etc/pihole-stack/dns-tests.conf; if pihole-stack check >/tmp/o; then echo "not noticed"; exit 1; fi; grep "✗" /tmp/o; sed -i "$ d" /etc/pihole-stack/dns-tests.conf'
t "own checks and update steps"; vm 'cd /etc/pihole-stack; printf "#!/bin/sh\necho own-output; exit 3\n" > check.d/10-own; printf "#!/bin/sh\necho \$PIHOLE_STACK_UPDATE > /root/hook-ran\n" > post-update.d/10-own
  chmod 755 check.d/10-own post-update.d/10-own
  if pihole-stack check > /tmp/o; then echo "failing check.d not noticed"; exit 1; fi; grep "10-own (exit code 3)" /tmp/o; grep own-output /tmp/o
  if pihole-stack update --os > /tmp/o 2>&1; then echo "update ignored the failed check"; exit 1; fi; test ! -e /root/hook-ran; grep "did not run" /tmp/o
  printf "#!/bin/sh\nexit 0\n" > check.d/10-own; pihole-stack update --os > /tmp/o 2>&1 || { tail -30 /tmp/o; exit 1; }; grep -x os /root/hook-ran
  chmod 777 post-update.d/10-own; rm /root/hook-ran; pihole-stack update --os > /tmp/o 2>&1; test ! -e /root/hook-ran; grep "skipped: it and its folder" /tmp/o; chmod 755 post-update.d/10-own'
t "a new major version of Pi-hole needs a yes"   # a fake curl says 99.0 is out, a fake pihole notes each update
vm 'mkdir -p /root/fake; : > /root/fake/ran
  printf "#!/bin/bash\ncase \"\$*\" in *github.com/pi-hole/*) echo -n https://github.com/pi-hole/x/releases/tag/v99.0 ;; *) exec /usr/bin/curl \"\$@\" ;; esac\n" > /root/fake/curl
  printf "#!/bin/sh\necho \"\$*\" >> /root/fake/ran\n" > /root/fake/pihole; chmod 755 /root/fake/curl /root/fake/pihole
  export PATH=/root/fake:$PATH; ran() { wc -l < /root/fake/ran; }
  pihole-stack update < /dev/null > /tmp/o 2>&1 || { tail -30 /tmp/o; exit 1; }; grep "new major version" /tmp/o; grep "Pi-hole was not updated" /tmp/o; test "$(ran)" = 0
  echo no | script -qec "pihole-stack update" /dev/null > /tmp/o; grep "Pi-hole was not updated" /tmp/o; test "$(ran)" = 0
  echo yes | script -qec "pihole-stack update" /dev/null > /tmp/o; test "$(ran)" = 1
  pihole-stack update --major < /dev/null > /tmp/o 2>&1; test "$(ran)" = 2; grep -x -- -up /root/fake/ran'
t "second run, local change is kept"; vm 'echo "# mine" >> /etc/valkey/valkey.conf; cd /root/repo && ./install.sh --yes && ls /etc/valkey/*.before-* && grep -q ROUTER_DNS=10.0.2.3 /etc/pihole-stack/stack.conf && test -x /etc/pihole-stack/post-update.d/10-own'
t "only changed services restart"
vm 'pids() { systemctl show -p MainPID --value valkey-server unbound pihole-FTL | xargs; }
  cd /root/repo; read -r v u p <<< "$(pids)"; ./install.sh --yes > /tmp/o; test "$(pids)" = "$v $u $p"; grep -c "not restarted" /tmp/o | grep -x 3
  echo "# mine" >> /etc/valkey/valkey.conf; ./install.sh --yes >/dev/null; read -r v2 u2 p2 <<< "$(pids)"; test "$v2" != "$v"; test "$u2" != "$u"; test "$p2" = "$p"   # Unbound follows Valkey
  REBIND_ALLOW="plex.direct example.org" ./install.sh --yes >/dev/null; read -r v3 u3 p3 <<< "$(pids)"; test "$u3" != "$u2"; test "$v3 $p3" = "$v2 $p"
  touch /var/lib/pihole-stack/restart-pihole-FTL; ./install.sh --yes >/dev/null; read -r v4 u4 p4 <<< "$(pids)"; test "$p4" != "$p"; test "$v4 $u4" = "$v3 $u3"
  systemctl stop unbound; ./install.sh --yes >/dev/null; systemctl is-active unbound; ! ls /var/lib/pihole-stack/restart-* 2>/dev/null || exit 1'
t "loop guard covers the /24 networks of a /16"; vm 'cd /root/repo && LAN_CIDR=10.0.0.0/16 ./install.sh --yes >/dev/null && grep -c "^local=" /etc/dnsmasq.d/91-pihole-stack-loopguard.conf | grep -x 257
  for n in 0.0 0.7 0.255; do dig @127.0.0.1 lb._dns-sd._udp.$n.0.10.in-addr.arpa PTR +time=3 | grep "status: NXDOMAIN"; done; sleep 1
  if grep "forwarded lb._dns-sd._udp" /var/log/pihole/pihole.log; then echo "sent to the router"; exit 1; fi'
t "self-update"   # a fake curl plays GitHub: release 99.0.0 is this checkout with another VERSION
vm 'pihole-stack | head -1 | grep -F "pihole-stack $(cat /root/repo/VERSION) "
  cp -r /root/repo /root/r99 && echo 99.0.0 > /root/r99/VERSION && tar -czf /root/r99.tar.gz -C /root r99
  cat > /usr/local/bin/curl <<"SH"
#!/bin/bash
out=""; for ((i=1; i<=$#; i++)); do [ "${!i}" = -o ] && { n=$((i+1)); out=${!n}; }; done
case "$*" in
  *pihole-unbound-redis-failover/releases/latest*) echo -n https://github.com/magicdude4eva/pihole-unbound-redis-failover/releases/tag/v99.0.0 ;;
  *pihole-unbound-redis-failover/archive/refs/tags/v99.0.0.tar.gz*) cp /root/r99.tar.gz "$out" ;;
  *) exec /usr/bin/curl "$@" ;;
esac
SH
  chmod 755 /usr/local/bin/curl
  pihole-stack self-update --check | grep 99.0.0
  /opt/pihole-stack/lib/count-updates.sh; grep -x stack=99.0.0 /var/lib/pihole-stack/updates; /etc/update-motd.d/15-pihole-stack | grep "pihole-stack 99.0.0"
  echo no | script -qec "pihole-stack update --os" /dev/null > /tmp/o; grep "Not updated" /tmp/o; grep "OS packages" /tmp/o
  echo no | script -qec "pihole-stack" /dev/null > /tmp/o; grep "Not updated" /tmp/o; grep "Usage:" /tmp/o
  echo no | script -qec "pihole-stack check" /dev/null > /tmp/o; grep "Not updated" /tmp/o; grep "✓" /tmp/o | tail -1
  pihole-stack < /dev/null > /tmp/o; if grep "newer version" /tmp/o; then echo "a script was asked"; exit 1; fi; grep -F "pihole-stack $(cat /root/repo/VERSION) " /tmp/o
  before=$(systemctl show -p MainPID --value valkey-server unbound pihole-FTL | xargs)
  echo yes | script -qec "pihole-stack build-unbound --force 0" /dev/null > /tmp/o || true; grep "pihole-stack 99.0.0 is installed" /tmp/o; grep "Unknown argument: 0" /tmp/o
  test "$(systemctl show -p MainPID --value valkey-server unbound pihole-FTL | xargs)" = "$before"   # same settings: DNS was not touched
  grep "^pihole-stack 99.0.0 " /tmp/o; pihole-stack | head -1 | grep "^pihole-stack 99.0.0 "; grep -q ROUTER_DNS=10.0.2.3 /etc/pihole-stack/stack.conf; grep -x UNBOUND_SOURCE=package /etc/pihole-stack/stack.conf
  pihole-stack self-update | grep "is current"; grep -x stack= /var/lib/pihole-stack/updates; ls -d /var/tmp/pihole-stack.* 2>/dev/null && exit 1; rm /usr/local/bin/curl; pihole-stack check'
t "uninstall"; vm '/opt/pihole-stack/install.sh --uninstall --yes; pihole-FTL --config dns.revServers; pihole-FTL --config dns.upstreams; ! pihole-FTL --config dns.revServers | grep true || exit 1; dig @127.0.0.1 example.com +short | grep -E "^[0-9.]+\$"; test ! -e /etc/unbound/unbound.conf.d/pihole-stack.conf; test -e /etc/unbound/unbound.conf.d/remote-control.conf; test -z "$(systemctl --failed --plain --no-legend)"'
echo; echo "VM test passed."
