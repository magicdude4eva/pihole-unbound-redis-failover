# Tuning

What differs from the defaults, and why. Files: [files/](../files).

## Is the Redis cache worth it?

For speed alone, barely. Pi-hole caches too and answers most repeated questions itself. On my network Unbound's memory cache answered only about 400 of 246,000 queries in five days, because Pi-hole had already answered the rest. What Valkey adds:

- The cache survives a restart or reboot, and expired records are still there when a name server doesn't answer.
- It costs about 10 MB of memory for 28,000 records.

The hit rate in the banner looks better than it is: an expired record also counts as found, but Unbound still asks again.

## Unbound

| Setting | Why |
|---|---|
| `interface: 127.0.0.1` | Only Pi-hole may ask. An open resolver gets abused. |
| `do-ip6: no` | Works on every connection. AAAA answers still come. Use `yes` only with reliable IPv6. |
| `num-threads`, slabs | Number of cores, at most 4. Slabs: next power of 2. |
| `so-rcvbuf`, `so-sndbuf: 4m` | Room for bursts. Older kernels need the matching sysctl values, which are included. |
| `edns-buffer-size: 1232` | Avoids fragmented UDP packets, which often get lost. Pi-hole uses the same. |
| `cache-min-ttl: 0` | Respects what domains say. A forced minimum breaks services that move quickly. |
| `prefetch`, `prefetch-key` | Renews popular names before they expire. |
| `serve-expired` + `client-timeout: 1800` | If a domain doesn't answer within 1.8 s, you get the last known address. |
| `auth-zone "."` | Local copy of the root zone: one step less, and root servers don't see your lookups. |
| `private-address` | Drops private addresses from public answers (DNS rebinding). Plex needs an exception: `plex.direct`. |
| `unwanted-reply-threshold: 10000000` | The value the manual suggests. A low value can empty the cache without an attack. |
| `use-caps-for-id: no` | Breaks some domains and adds little next to DNSSEC. |
| `ede: yes` | Pi-hole shows why a lookup failed. |

`module-config: "validator cachedb iterator"`: the order matters, `cachedb` stands right before `iterator`.

## Valkey

No TCP port, 64 MB limit, oldest records go first. It saves rarely (every 2 or 12 hours) to spare the SD card, and at shutdown.

## Pi-hole

| Setting | Why |
|---|---|
| `dns.dnssec = false` | Unbound already checks. `proxy-dnssec` passes the result on. |
| `database.DBinterval = 300` | Writes the query database every 5 minutes instead of every minute. One hour was too long: a restart then took 32 s. |
| `database.maxDBdays = 14` | Only on a new installation: smaller database. |
| `dns.EDNS0ECS = false` | Unbound doesn't use the client address. |
| `ntp.* = false` | systemd keeps the time. |

Keep the rate limit (1000 queries per minute and client). Normal devices stayed below 530 here, and it limits the damage of a loop.

## System

- **log2ram**: 256 MB for `/var/log`. Up to a day of logs is lost in a power cut. The default size is smaller and Pi-hole's query log fills it.
- **vm.overcommit_memory = 1**: otherwise Valkey can fail to save when memory is low.
- **Time servers by IP**: wrong clock → DNSSEC fails → no DNS → no time server by name.
- **No `rpi-update`**: it installs test kernels. Kernel and firmware come from apt.

## Testing DNS in scripts

`dig +short` prints connection errors to standard output. So this is true even when the server is dead:

```bash
dig +short example.com @127.0.0.1 | grep -q .
```

Look for an address instead: `grep -qE '^[0-9.]+$'`.
