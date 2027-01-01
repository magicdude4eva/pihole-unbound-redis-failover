# Failover (optional)

One Pi-hole is a single point of failure: when it reboots, the whole house is offline. A second one fixes that.

```
router (DHCP) hands out both addresses
   ├─ 192.168.1.10   primary: Raspberry Pi
   └─ 192.168.1.201  failover: container on a NAS, or a second Pi
                     lists and DNS settings copied from the primary every hour
```

**How it behaves:** DHCP has no "only if the first one is down". Devices may ask either one at any time, and switch after a timeout of a few seconds. So both must block and answer the same, and the query statistics are split between them.

Each has its own Unbound and cache. If the failover asked the primary, it would fail together with it.

## Option A: second Raspberry Pi or VM

Run the same installer there. Then sync the lists with [nebula-sync](https://github.com/lovelaze/nebula-sync) on any machine with Docker, using the `nebula-sync` settings from [compose.yaml](../failover/compose.yaml).

## Option B: container on a NAS or server

[failover/](../failover) builds one image from the official Pi-hole image, the signed Unbound release and Valkey.

1. Copy the folder `failover` to the Docker host.
2. `cp env.example .env` and fill in addresses and network interface. Choose a free address outside the DHCP range. Take the [Pi-hole image](https://hub.docker.com/r/pihole/pihole/tags) with the same versions as your primary (`pihole -v`).
3. Create the passwords. Use an app password of the primary (**Settings > Web interface / API**, expert view):

   ```bash
   mkdir -p secrets && chmod 700 secrets
   nano secrets/admin_password   # password for the failover
   nano secrets/sync_primary     # http://192.168.1.10|APP_PASSWORD_OF_THE_PRIMARY
   nano secrets/sync_replicas    # http://127.0.0.1|PASSWORD_OF_THE_FAILOVER
   chmod 400 secrets/* && chown 1001 secrets/sync_*
   ```

4. Start and test it from another computer:

   ```bash
   docker compose up -d --build
   dig @192.168.1.201 example.com
   ```

5. Start the sync, and check `docker logs pihole-failover-sync`:

   ```bash
   docker compose --profile sync up -d
   ```

6. Add the address as second DNS server in your router.

Good to know:

- With macvlan, the Docker host itself can't reach the container. Other devices can. To let the host use it too, add a second, normal bridge network.
- `unbound.conf` needs the same `private-domain` exceptions as the primary.
- Values set through `FTLCONF_` in `compose.yaml` can't be overwritten by the sync. That protects what must stay different.

## What the sync doesn't copy

nebula-sync copies lists, groups, clients and Pi-hole's settings, but not the files in `/etc/dnsmasq.d`. If you use [split DNS](network.md#split-dns-your-own-domain-inside-and-outside), copy them to `failover/dnsmasq.d/` and run `docker restart pihole-failover`. Forgetting this is the most likely reason for two different answers.

If you automate it, check the files before you use them: dnsmasq can start programs (`dhcp-script=`). At home I do it like this:

1. Every hour the primary writes its `dnsmasq.d` files and a fingerprint of its lists to a network share.
2. Every minute the NAS looks for a change. It accepts only known directives, runs `pihole-FTL dnsmasq-test`, restarts and tests a few names. If one fails, the old files come back.
3. After an update the primary writes its versions to the share. The NAS builds a matching image, tests it and keeps the old one if a test fails.

Update the primary first, and the failover only when the primary passes `pihole-stack check`.

## Test it

Do this once after the setup and after larger changes, while you are at home:

```bash
sudo systemctl stop pihole-FTL
```

Browse on a phone and a computer for a few minutes. The first page may be slow, then everything should work, without ads. Then:

```bash
sudo systemctl start pihole-FTL
```
