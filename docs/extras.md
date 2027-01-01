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

## Backup

- **Settings**: Settings > Teleporter in Pi-hole, after larger changes.
- **Whole SD card**: [image-backup.sh](../extras/image-backup.sh) copies the running card to a network share every night and keeps 7 days. The image holds passwords and keys, so restrict access to the share. Test a restore once.
