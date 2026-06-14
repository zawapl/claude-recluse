#!/usr/bin/env bash
#
# Gateway entrypoint: NAT egress + bidirectional port forwarding + host-access
# restriction.
#
# Policy
# ------
#   * The container has UNRESTRICTED egress to the public internet (NAT). The
#     gateway does NOT filter which hosts/domains it can reach.
#   * The gateway's firewall role is narrow: the container may reach the DOCKER
#     HOST and private LAN networks ONLY on the explicitly forwarded ports
#     (CLAUDE_TO_HOST_PORTS). Everything else toward the host/LAN is dropped.
#   * Ports are also forwarded host -> container (HOST_TO_CLAUDE_PORTS).
#
set -euo pipefail
log() { printf '[gateway] %s\n' "$*" >&2; }

INTERNAL_SUBNET="${INTERNAL_SUBNET:-10.100.0.0/24}"
GATEWAY_INTERNAL_IP="${GATEWAY_INTERNAL_IP:-10.100.0.2}"
CLAUDE_IP="${CLAUDE_IP:-10.100.0.3}"
UPSTREAM_DNS="${UPSTREAM_DNS:-1.1.1.1 8.8.8.8}"

# Port forwarding (comma-separated):
#   HOST_TO_CLAUDE_PORTS: "HOSTPORT:CLAUDEPORT/proto"  (published on the host)
#   CLAUDE_TO_HOST_PORTS: "GWPORT:HOSTPORT/proto"      (agent -> docker host)
HOST_TO_CLAUDE_PORTS="${HOST_TO_CLAUDE_PORTS:-}"
CLAUDE_TO_HOST_PORTS="${CLAUDE_TO_HOST_PORTS:-}"

EXT_IF="$(ip -o -4 route show default | awk '{print $5; exit}')"
[[ -z "${EXT_IF}" ]] && { log "FATAL: no external interface"; exit 1; }

# Wait for claude-internal to be connected (attached just after run).
INT_IF=""
for _ in $(seq 1 30); do
    INT_IF="$(ip -o -4 addr show | awk -v net="${GATEWAY_INTERNAL_IP%.*}." \
                '$4 ~ net {print $2; exit}')"
    [[ -n "${INT_IF}" ]] && break
    sleep 1
done
[[ -z "${INT_IF}" ]] && { log "FATAL: internal interface never appeared"; exit 1; }
log "external=${EXT_IF} internal=${INT_IF}"

# The docker host, so we can both forward allowed ports to it and block the rest.
HOST_IP="$(getent hosts host.docker.internal 2>/dev/null | awk '{print $1; exit}' || true)"

# IP forwarding is already enabled for this netns via the container's
# `--sysctl net.ipv4.ip_forward=1` flag. /proc/sys is read-only on Docker
# Desktop, so only write if needed and never abort over it.
if [[ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null || echo 0)" != "1" ]]; then
    echo 1 > /proc/sys/net/ipv4/ip_forward 2>/dev/null \
        || log "WARN: could not write ip_forward; relying on --sysctl flag"
fi

# --- iptables ---------------------------------------------------------------
ip6tables -P INPUT DROP   2>/dev/null || true
ip6tables -P OUTPUT DROP  2>/dev/null || true
ip6tables -P FORWARD DROP 2>/dev/null || true

iptables -F
iptables -t nat -F
iptables -P INPUT   DROP
iptables -P FORWARD DROP
iptables -P OUTPUT  ACCEPT

# INPUT (terminating on the gateway itself)
iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A INPUT -i "${INT_IF}" -p udp --dport 53 -j ACCEPT
iptables -A INPUT -i "${INT_IF}" -p tcp --dport 53 -j ACCEPT
iptables -A INPUT -i "${INT_IF}" -p icmp --icmp-type echo-request -j ACCEPT

# NAT: masquerade everything leaving via the external interface.
iptables -t nat -A POSTROUTING -o "${EXT_IF}" -j MASQUERADE

# Clamp TCP MSS to the path MTU. Without this, the small handshake packets get
# through but larger TLS packets can be silently dropped across the double
# bridge on Docker Desktop / WSL2 - the classic "DNS works but HTTPS hangs".
iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN \
    -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null \
    || log "WARN: could not install MSS clamp (TCPMSS target unavailable)"

# FORWARD: allow return traffic first.
iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# --- host -> claude port forwarding -----------------------------------------
if [[ -n "${HOST_TO_CLAUDE_PORTS}" ]]; then
    IFS=',' read -ra MAPS <<< "${HOST_TO_CLAUDE_PORTS}"
    for map in "${MAPS[@]}"; do
        map="$(echo "$map" | xargs)"; [[ -z "$map" ]] && continue
        proto="${map##*/}"; [[ "$proto" == "$map" ]] && proto="tcp"
        spec="${map%/*}"; hostport="${spec%%:*}"; claudeport="${spec##*:}"
        log "forward host:${hostport} -> claude:${claudeport}/${proto}"
        iptables -t nat -A PREROUTING -i "${EXT_IF}" -p "${proto}" --dport "${hostport}" \
            -j DNAT --to-destination "${CLAUDE_IP}:${claudeport}"
        iptables -A FORWARD -p "${proto}" -d "${CLAUDE_IP}" --dport "${claudeport}" -j ACCEPT
        iptables -t nat -A POSTROUTING -o "${INT_IF}" -p "${proto}" \
            -d "${CLAUDE_IP}" --dport "${claudeport}" -j MASQUERADE
    done
fi

# --- claude -> host port forwarding (the ALLOWED host ports) -----------------
# The agent connects to  <gateway>:GWPORT  and it is forwarded to host:HOSTPORT.
# These ACCEPTs come BEFORE the host/private DROP below, so they are the only
# way the container can reach the docker host.
if [[ -n "${CLAUDE_TO_HOST_PORTS}" ]]; then
    if [[ -z "${HOST_IP}" ]]; then
        log "WARN: CLAUDE_TO_HOST_PORTS set but host.docker.internal did not resolve; skipping"
    else
        IFS=',' read -ra MAPS <<< "${CLAUDE_TO_HOST_PORTS}"
        for map in "${MAPS[@]}"; do
            map="$(echo "$map" | xargs)"; [[ -z "$map" ]] && continue
            proto="${map##*/}"; [[ "$proto" == "$map" ]] && proto="tcp"
            spec="${map%/*}"; gwport="${spec%%:*}"; hostport="${spec##*:}"
            log "allow claude->gw:${gwport} -> host:${hostport}/${proto} (host ${HOST_IP})"
            iptables -t nat -A PREROUTING -i "${INT_IF}" -p "${proto}" \
                -d "${GATEWAY_INTERNAL_IP}" --dport "${gwport}" \
                -j DNAT --to-destination "${HOST_IP}:${hostport}"
            iptables -A FORWARD -i "${INT_IF}" -p "${proto}" \
                -d "${HOST_IP}" --dport "${hostport}" -j ACCEPT
            iptables -t nat -A POSTROUTING -o "${EXT_IF}" -p "${proto}" \
                -d "${HOST_IP}" --dport "${hostport}" -j MASQUERADE
        done
    fi
fi

# --- Host-access restriction ------------------------------------------------
# Block the container from reaching the docker host and private LAN networks on
# anything other than the ports allowed just above. (Intra-subnet traffic and
# DNS to the gateway are INPUT, not FORWARD, so they are unaffected.)
[[ -n "${HOST_IP}" ]] && iptables -A FORWARD -i "${INT_IF}" -d "${HOST_IP}" -j DROP
for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16; do
    iptables -A FORWARD -i "${INT_IF}" -d "${net}" -j DROP
done

# --- Unrestricted egress to the public internet -----------------------------
iptables -A FORWARD -i "${INT_IF}" -o "${EXT_IF}" -j ACCEPT

# --- dnsmasq: plain forwarding resolver ----------------------
# (IPv4-only resolution is enforced container-side via the glibc `no-aaaa`
# resolver option, which Debian's dnsmasq cannot do itself.)
{
    echo "user=root"
    echo "interface=${INT_IF}"
    echo "bind-interfaces"
    echo "listen-address=${GATEWAY_INTERNAL_IP}"
    echo "no-resolv"
    echo "no-hosts"
    for s in ${UPSTREAM_DNS}; do echo "server=${s}"; done
} > /etc/dnsmasq-gateway.conf

log "starting dnsmasq (forwarder)"
dnsmasq --conf-file=/etc/dnsmasq-gateway.conf --keep-in-foreground &
DNSMASQ_PID=$!

log "gateway ready (open egress; host reachable only on forwarded ports)"
wait "${DNSMASQ_PID}"
