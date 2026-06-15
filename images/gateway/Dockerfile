# syntax=docker/dockerfile:1
#
# Gateway / network-namespace owner.
#
# This container owns the shared network namespace that the agent joins
# (`--network container:<gateway>`). It runs only socat proxies for forwarded
# host services and then sleeps - it holds NO capabilities and runs as a
# non-root user. The firewall is installed by a SEPARATE short-lived
# `firewall-init` invocation of THIS image (run with NET_ADMIN), which exits
# before the agent starts, so once the agent is up no container in the sandbox
# can modify the firewall.
FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
        iptables \
        iproute2 \
        dnsutils \
        ca-certificates \
        socat \
        bash \
    && rm -rf /var/lib/apt/lists/*

# Use the legacy iptables backend (most reliable inside the Docker Desktop
# LinuxKit kernel).
RUN update-alternatives --set iptables  /usr/sbin/iptables-legacy  && \
    update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy

COPY firewall-init.sh /usr/local/bin/firewall-init.sh
COPY entrypoint.sh    /usr/local/bin/gateway-entrypoint.sh
RUN chmod +x /usr/local/bin/firewall-init.sh /usr/local/bin/gateway-entrypoint.sh

# Use CMD (not ENTRYPOINT) so the launcher can override it: the long-running
# gateway runs the default CMD below (unprivileged, via --user 65532 +
# --cap-drop ALL), while firewall-init is launched as
# `docker run <image> /usr/local/bin/firewall-init.sh` (root + NET_ADMIN), which
# replaces the CMD.
CMD ["/usr/local/bin/gateway-entrypoint.sh"]
