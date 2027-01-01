# Failover Pi-hole: official Pi-hole image + Unbound (signed release, built here) + Valkey, in one container.
ARG PIHOLE_TAG=2026.12.0
FROM pihole/pihole:${PIHOLE_TAG} AS base

# Same Alpine as the final image, so the libraries match
FROM base AS build
ARG UNBOUND_VERSION=1.26.3
RUN apk add --no-cache build-base openssl-dev expat-dev libevent-dev hiredis-dev nghttp2-dev gnupg curl
COPY nlnetlabs-releases-g2.asc /tmp/
RUN set -eux; cd /tmp; \
    url=https://nlnetlabs.nl/downloads/unbound/unbound-${UNBOUND_VERSION}.tar.gz; \
    curl -fsSLO "$url"; curl -fsSLO "$url.asc"; \
    gpg --dearmor < nlnetlabs-releases-g2.asc > keys.gpg; \
    gpgv --keyring /tmp/keys.gpg unbound-${UNBOUND_VERSION}.tar.gz.asc unbound-${UNBOUND_VERSION}.tar.gz; \
    tar xzf unbound-${UNBOUND_VERSION}.tar.gz; cd unbound-${UNBOUND_VERSION}; \
    CFLAGS="-O2" ./configure -q --prefix=/usr --sysconfdir=/etc --localstatedir=/var --runstatedir=/run \
      --with-chroot-dir= --with-pidfile=/run/unbound.pid --with-rootkey-file=/var/lib/unbound/root.key \
      --with-libevent --with-libhiredis --with-libnghttp2 --enable-cachedb --enable-subnet \
      --enable-tfo-client --enable-tfo-server --disable-rpath; \
    make -s -j"$(nproc)"; make -s install DESTDIR=/out; \
    rm -rf /out/usr/include /out/usr/share/man /out/usr/lib/*.a /out/usr/lib/*.la /out/etc/unbound

FROM base
RUN apk add --no-cache valkey valkey-cli libevent hiredis nghttp2-libs expat \
 && addgroup -S unbound && adduser -S -D -H -h /var/lib/unbound -s /sbin/nologin -G unbound unbound \
 && addgroup unbound valkey
COPY --from=build /out/ /
COPY entrypoint.sh /usr/local/bin/failover-entrypoint.sh
RUN set -eux; chmod 0755 /usr/local/bin/failover-entrypoint.sh; unbound -V | head -1; \
    install -d /usr/share/unbound; curl -fsSL -o /usr/share/unbound/root.hints https://www.internic.net/domain/named.root; \
    unbound-anchor -a /usr/share/unbound/root.key -r /usr/share/unbound/root.hints || test -s /usr/share/unbound/root.key
# Both paths, so a dead Unbound behind a living Pi-hole also counts as unhealthy.
# Look for an address: dig +short prints connection errors to stdout, so "any output" would always pass.
HEALTHCHECK --interval=30s --timeout=10s --start-period=300s --retries=3 \
  CMD dig +short +tries=1 +time=3 @127.0.0.1 -p 5335 example.com | grep -qE '^[0-9.]+$' \
   && dig +short +tries=1 +time=3 @127.0.0.1 example.com | grep -qE '^[0-9.]+$' || exit 1
ENTRYPOINT ["/usr/local/bin/failover-entrypoint.sh"]
