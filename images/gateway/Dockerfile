# syntax=docker/dockerfile:1
#
# Gateway / egress-firewall image.
#
# Sits between the Claude container and the internet. It is attached to two
# networks: claude-internal (no internet) and claude-external (internet), does
# NAT + a default-deny egress firewall driven by an allowlist of domains, and
# forwards a configurable set of ports in both directions.
FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
        iptables \
        ipset \
        dnsmasq \
        iproute2 \
        dnsutils \
        ca-certificates \
        curl \
        bash \
    && rm -rf /var/lib/apt/lists/*

# ipset matches are far more reliable on the legacy iptables backend (this is
# also what the Docker Desktop LinuxKit kernel plays best with).
RUN update-alternatives --set iptables  /usr/sbin/iptables-legacy  && \
    update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy

COPY entrypoint.sh /usr/local/bin/gateway-entrypoint.sh
RUN chmod +x /usr/local/bin/gateway-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/gateway-entrypoint.sh"]
