# Network

## Router

- Hand out the Pi as the only DNS server by DHCP. With a [failover](failover.md), hand out both.
- If other networks (VLANs) should use it: set **Settings > DNS > Interface settings** in Pi-hole to *Permit all origins*, and make sure the firewall blocks port 53 from the internet.
- Some devices ignore DHCP and ask 8.8.8.8. If your router can, redirect port 53 from all devices except the Pi-holes to the Pi, and block port 853. Redirected devices then show up in Pi-hole with the address of the router.

## Names of local devices

If your router knows them, set `ROUTER_DNS`, `LAN_CIDR` and `LOCAL_DOMAIN`. Pi-hole then sends only local names and reverse lookups there. Otherwise add them in Pi-hole under **Settings > Local DNS Records**. `home.arpa` is the domain reserved for home networks.

### The loop

Pi-hole asks the router for `printer.home.arpa`. The router doesn't know it and asks its own DNS server, which is Pi-hole. On my network this reached about 6,000 packets per second and filled `/var/log`.

- Fix it on the router: it must answer its local domain itself and never forward it. In dnsmasq: `local=/home.arpa/` and `local=/168.192.in-addr.arpa/`.
- The installer adds a guard for service-discovery lookups (`91-pihole-stack-loopguard.conf`), the usual trigger. It covers the reverse names of every /24 network in `LAN_CIDR`; for a /8 only those in the same /16 as the router. It is a second safety net, not the fix.
- How to notice: a flood of queries from the router's address in `/var/log/pihole/pihole.log`.

## Split DNS: your own domain inside and outside

Say `example.com` is public, but your services at home run behind a reverse proxy at 192.168.1.20. Create `/etc/dnsmasq.d/10-split-dns.conf`:

```
# Everything below example.com goes to the reverse proxy ...
address=/*.example.com/192.168.1.20
# ... except what lives on the internet
server=/example.com/127.0.0.1#5335
server=/www.example.com/127.0.0.1#5335
server=/autoconfig.example.com/127.0.0.1#5335
server=/autodiscover.example.com/127.0.0.1#5335
server=/_domainkey.example.com/127.0.0.1#5335
```

Test, then restart. Pi-hole 6 has no `restartdns`:

```bash
sudo pihole-FTL dnsmasq-test && sudo systemctl restart pihole-FTL
```

With a wildcard, mail records and verification names are easy to forget. Add them to `/etc/pihole-stack/dns-tests.conf`, so `pihole-stack check` notices.
