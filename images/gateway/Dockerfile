# syntax=docker/dockerfile:1
#
# Gateway / egress-NAT + port-forwarding container.
#
# Gives the Claude container unrestricted internet egress via NAT, forwards a
# configurable set of ports in both directions, and restricts the container's
# access to the docker host to an explicit set of ports.
FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
        iptables \
        dnsmasq \
        iproute2 \
        dnsutils \
        ca-certificates \
        curl \
        bash \
    && rm -rf /var/lib/apt/lists/*

# Use the legacy iptables backend (most reliable inside the Docker Desktop
# LinuxKit kernel).
RUN update-alternatives --set iptables  /usr/sbin/iptables-legacy  && \
    update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy

COPY entrypoint.sh /usr/local/bin/gateway-entrypoint.sh
RUN chmod +x /usr/local/bin/gateway-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/gateway-entrypoint.sh"]
