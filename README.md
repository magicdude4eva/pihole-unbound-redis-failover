# Pi-hole + Unbound + Redis + Failover

[![Test](https://github.com/magicdude4eva/pihole-unbound-redis-failover/actions/workflows/test.yml/badge.svg)](https://github.com/magicdude4eva/pihole-unbound-redis-failover/actions/workflows/test.yml)

Ad blocking and private DNS for a home network on a Raspberry Pi. Pi-hole filters, Unbound finds the answers itself instead of asking Google or Cloudflare, and a small Redis-compatible cache keeps them across restarts. An optional second Pi-hole takes over when the first one is down.

```
devices ──▶ Pi-hole :53 ──▶ Unbound 127.0.0.1:5335 ──▶ root, TLD and domain name servers
            blocklists,       DNSSEC check,               (no public resolver in between)
            local names       memory cache ──▶ Valkey (Unix socket)
```

This is the setup I run at home, cleaned up so others can use it. It replaces [PiHoleCloudFlareD](https://github.com/magicdude4eva/PiHoleCloudFlareD).

**About "Redis":** the cache is [Valkey](https://valkey.io), the open-source continuation of Redis. Unbound talks to both the same way, and Debian 13 has the package.

## Install

You need a Raspberry Pi or another machine with **Raspberry Pi OS or Debian 13 (trixie)** or newer, and a fixed IP address for it.

```bash
curl -fsSL https://raw.githubusercontent.com/magicdude4eva/pihole-unbound-redis-failover/main/install.sh | sudo bash
```

The installer asks a few questions, shows its plan and waits for your yes. You can read [install.sh](install.sh) first, or look at the plan without changing anything:

```bash
curl -fsSL https://raw.githubusercontent.com/magicdude4eva/pihole-unbound-redis-failover/main/install.sh | sudo bash -s -- --dry-run
```

Then:

1. Reboot once, if you chose log2ram, and run `sudo pihole-stack check`.
2. Enter the address of the Pi as DNS server in the DHCP settings of your router. Don't add a public DNS server as second entry: devices use both, and ads come back.

An existing Pi-hole 6 keeps its lists, clients and password. Only the settings in the plan change. The installer stops if it finds a self-compiled Unbound or a Valkey/Redis that something else may use.

## What you get

| Part | What it does |
|---|---|
| Pi-hole 6 | From the official installer, with Unbound as its only upstream |
| Unbound | Recursive resolver with DNSSEC, local copy of the root zone and protection against DNS rebinding |
| Valkey | 64 MB second-level cache, reachable only through a Unix socket |
| log2ram (optional) | `/var/log` in RAM, written to the SD card once a day |
| Login banner (optional) | System, DNS chain, cache and available updates at each SSH login |
| Time servers by IP (optional) | A Pi has no clock battery, and DNSSEC fails with a wrong time |
| Timers | Root hints and trust anchor monthly, update count daily |

The banner:

```
 pihole  Raspberry Pi 4 Model B · Debian GNU/Linux 13 (trixie) · 6.18.65+rpt-rpi-v8

 Uptime   › 4 d 23 h 17 min  load 0.19 · 45.2 °C
 Memory   › 455 of 3795 MB used
 Disk     › 6.4G of 59G used (12%)  logs in RAM 35%
 Address  › 192.168.1.10
 DNS      › Pi-hole → Unbound → Valkey
 Cache    › 28314 records, 10.32M  found 99 % of 293025 lookups
 Updates  › none
```

## Commands

```bash
sudo pihole-stack check
```

Tests every part: services, cache, DNSSEC, blocking and your own list of names in `/etc/pihole-stack/dns-tests.conf`. Put the names your network depends on into that list.

```bash
sudo pihole-stack update
```

Updates the OS and Pi-hole, then runs the check. Nothing updates by itself: DNS is the wrong thing to break at night. `--os` leaves Pi-hole out.

A new major version of Pi-hole (6 to 7) is only installed after you say yes: `pihole -up` would move to it without asking, and going back is not a simple downgrade. Without a terminal the answer is no; `--major` allows it. `pihole -up` run by hand is not guarded.

If there is a newer [release](https://github.com/magicdude4eva/pihole-unbound-redis-failover/releases) of pihole-stack, `pihole-stack` offers it when you run it, with or without a command, and the banner shows it. Nothing is installed without your yes; without an answer it goes on after 30 seconds. An update restarts Pi-hole, Unbound and Valkey only if their settings changed, so most of them don't interrupt DNS. Scripts are never asked: they can use `pihole-stack self-update --yes`, or `--check` to only look.

To add your own checks and update steps, see [Your own scripts](docs/extras.md#your-own-scripts).

| Command | |
|---|---|
| `pihole-stack build-unbound` | Build the latest Unbound release from source, if it is newer than Debian's package |
| `pihole-stack roothints` | Refresh root hints and trust anchor now |
| `pihole-stack uninstall` | Put the previous configuration back |

### Package or own build of Unbound?

Use the package, unless you need a release Debian doesn't have yet. Debian 13 builds Unbound with Redis support and updates it through its security channel. The own build checks the signature of NLnet Labs, installs next to the package, and goes back to the previous version if a check fails. But you have to run it yourself for every security fix.

## Settings

The answers are in `/etc/pihole-stack/stack.conf`. Change them there and run the installer again, or pass them along:

```bash
curl -fsSL https://raw.githubusercontent.com/magicdude4eva/pihole-unbound-redis-failover/main/install.sh | sudo ROUTER_DNS=192.168.1.1 LAN_CIDR=192.168.1.0/24 LOCAL_DOMAIN=home.arpa bash -s -- --yes
```

`install.sh --help` lists them all. Your own Unbound options belong in a new file in `/etc/unbound/unbound.conf.d/`, your own local names in Pi-hole or a new file in `/etc/dnsmasq.d/`. The installer doesn't touch those.

## More

- [Tuning](docs/tuning.md): every setting that differs from the default, and why
- [Network](docs/network.md): local names, split DNS, and how two DNS servers can loop
- [Failover](docs/failover.md): a second Pi-hole on a NAS or another Pi
- [Extras](docs/extras.md): blocklists, HTTPS certificate, your own scripts, SD card backup

## What is tested

Each change and every Monday, [GitHub Actions](.github/workflows/test.yml) installs it on a Debian 13 virtual machine (x86), with AppArmor on, a reboot, a second run and the uninstall. It also runs on arm64 in a container, builds Unbound from source on both, and starts the failover image.

Not tested automatically:

- A real Raspberry Pi. My own Pi 4 was moved to this installer by hand on 2027-01-01, from an existing Pi-hole, Unbound and Valkey.
- The list sync and the macvlan network of the failover.
- An existing Pi-hole with many own settings. Make a Teleporter export first (Settings > Teleporter).

## Credits

The Unbound settings started from [ar51an/unbound-redis](https://github.com/ar51an/unbound-redis) (Apache-2.0), the banner from the idea of [ar51an/raspberrypi-motd](https://github.com/ar51an/raspberrypi-motd) (MIT). It builds on [Pi-hole](https://pi-hole.net), [Unbound](https://nlnetlabs.nl/projects/unbound/), [Valkey](https://valkey.io), [log2ram](https://github.com/azlux/log2ram) and [nebula-sync](https://github.com/lovelaze/nebula-sync).

Independent project, not affiliated with any of them. Pi-hole is a registered trademark of Pi-hole LLC.

## License

[MIT](LICENSE)
