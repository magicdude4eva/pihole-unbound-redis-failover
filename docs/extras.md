# Extras

## Blocklists

A new installation starts with Pi-hole's default list. Don't collect lists: two or three good ones block the same and break less. I use these, added under **Lists**:

| List | Address |
|---|---|
| [OISD big](https://oisd.nl) | `https://big.oisd.nl` |
| [HaGeZi Pro](https://github.com/hagezi/dns-blocklists) | `https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/pro.txt` |
| HaGeZi Threat Intelligence | `https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/tif.txt` |
| HaGeZi encrypted DNS bypass | `https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/doh.txt` |

The last one stops browsers and apps from going around Pi-hole with DNS over HTTPS.

## HTTPS certificate for the web interface

With your own domain, [acme.sh](https://github.com/acmesh-official/acme.sh) gets a certificate through a DNS record, so nothing has to be reachable from the internet. As root, with the [DNS plugin of your provider](https://github.com/acmesh-official/acme.sh/wiki/dnsapi):

```bash
acme.sh --issue --server letsencrypt --dns dns_YOURPROVIDER -d pihole.example.com
```

```bash
acme.sh --install-cert -d pihole.example.com --reloadcmd 'install -o pihole -g pihole -m 600 /dev/null /etc/pihole/server.pem && cat /root/.acme.sh/pihole.example.com_ecc/pihole.example.com.key /root/.acme.sh/pihole.example.com_ecc/fullchain.cer > /etc/pihole/server.pem && systemctl restart pihole-FTL'
```

```bash
sudo pihole-FTL --config webserver.domain pihole.example.com && sudo pihole-FTL --config webserver.tls.cert /etc/pihole/server.pem
```

acme.sh renews it by its own cron job. Each renewal restarts Pi-hole, which takes a few seconds.

## Your own scripts

Executable files in these two folders run as root, in the order of their names. The installer creates the folders and never changes what is in them.

| Folder in `/etc/pihole-stack` | When |
|---|---|
| `check.d` | At the end of every `pihole-stack check`. Any exit code other than 0 counts as a failed check, and only then is the output shown. |
| `post-update.d` | At the end of `pihole-stack update`, only if the check passed. A failed script makes the update command fail too. `PIHOLE_STACK_UPDATE` is `full`, or `os` after `update --os`. |

For example, `/etc/pihole-stack/post-update.d/50-failover` tells a NAS which Unbound version to build for the failover:

```bash
#!/bin/bash
set -e
unbound -V | awk 'NR==1{print $2}' > /mnt/nas/failover/requested-version
```

Then `sudo chmod 755 /etc/pihole-stack/post-update.d/50-failover`. Files that are not executable, or that someone other than root can change, are skipped with a message. To switch one off, add `.disabled` to its name.

## Backup

- **Settings**: Settings > Teleporter in Pi-hole, after larger changes.
- **Whole SD card**: [image-backup.sh](../extras/image-backup.sh) copies the running card to a network share every night and keeps 7 days. The image holds passwords and keys, so restrict access to the share. Test a restore once.
