#!/usr/bin/env bash
#
# Gateway entrypoint: NAT + default-deny egress firewall + port forwarding.
#
# The container is started attached to claude-external (so published ports
# work), then claude-internal is connected a moment later with a static IP, so
# we wait for the internal interface to appear before configuring.
#
set -euo pipefail
log() { printf '[gateway] %s\n' "$*" >&2; }

INTERNAL_SUBNET="${INTERNAL_SUBNET:-10.100.0.0/24}"
GATEWAY_INTERNAL_IP="${GATEWAY_INTERNAL_IP:-10.100.0.2}"
CLAUDE_IP="${CLAUDE_IP:-10.100.0.3}"
ALLOWLIST_FILE="${ALLOWLIST_FILE:-/etc/gateway/allowlist.txt}"
UPSTREAM_DNS="${UPSTREAM_DNS:-1.1.1.1 8.8.8.8}"

# Port forwarding (comma-separated):
#   HOST_TO_CLAUDE_PORTS: "HOSTPORT:CLAUDEPORT/proto"  (published on the host)
#   CLAUDE_TO_HOST_PORTS: "GWPORT:HOSTPORT/proto"      (agent -> docker host)
HOST_TO_CLAUDE_PORTS="${HOST_TO_CLAUDE_PORTS:-}"
CLAUDE_TO_HOST_PORTS="${CLAUDE_TO_HOST_PORTS:-}"

EXT_IF="$(ip -o -4 route show default | awk '{print $5; exit}')"
[[ -z "${EXT_IF}" ]] && { log "FATAL: no external interface"; exit 1; }

# Wait for claude-internal to be connected.
INT_IF=""
for _ in $(seq 1 30); do
    INT_IF="$(ip -o -4 addr show | awk -v net="${GATEWAY_INTERNAL_IP%.*}." \
                '$4 ~ net {print $2; exit}')"
    [[ -n "${INT_IF}" ]] && break
    sleep 1
done
[[ -z "${INT_IF}" ]] && { log "FATAL: internal interface never appeared"; exit 1; }
log "external=${EXT_IF} internal=${INT_IF}"

HOST_IP="$(getent hosts host.docker.internal 2>/dev/null | awk '{print $1; exit}' || true)"

echo 1 > /proc/sys/net/ipv4/ip_forward

# Allowlist ipset (dnsmasq appends resolved IPs to it at lookup time).
ipset destroy allowlist 2>/dev/null || true
ipset create allowlist hash:ip family inet maxelem 262144

resolve_allowlist() {
    [[ -f "${ALLOWLIST_FILE}" ]] || return 0
    while read -r domain; do
        domain="${domain%%#*}"; domain="$(echo "$domain" | xargs)"
        [[ -z "$domain" ]] && continue
        for ip in $(getent ahostsv4 "$domain" 2>/dev/null | awk '{print $1}' | sort -u); do
            ipset add allowlist "$ip" 2>/dev/null || true
        done
    done < "${ALLOWLIST_FILE}"
}
resolve_allowlist   # pre-seed

# --- iptables: default-deny, NAT, allowlist egress ---
ip6tables -P INPUT DROP   2>/dev/null || true
ip6tables -P OUTPUT DROP  2>/dev/null || true
ip6tables -P FORWARD DROP 2>/dev/null || true

iptables -F
iptables -t nat -F
iptables -P INPUT   DROP
iptables -P FORWARD DROP
iptables -P OUTPUT  ACCEPT

iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A INPUT -i "${INT_IF}" -p udp --dport 53 -j ACCEPT
iptables -A INPUT -i "${INT_IF}" -p tcp --dport 53 -j ACCEPT
iptables -A INPUT -i "${INT_IF}" -p icmp --icmp-type echo-request -j ACCEPT

iptables -t nat -A POSTROUTING -o "${EXT_IF}" -j MASQUERADE

iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A FORWARD -i "${INT_IF}" -o "${EXT_IF}" -m set --match-set allowlist dst -j ACCEPT

# --- host -> claude ---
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

# --- claude -> docker host ---
if [[ -n "${CLAUDE_TO_HOST_PORTS}" ]]; then
    if [[ -z "${HOST_IP}" ]]; then
        log "WARN: CLAUDE_TO_HOST_PORTS set but host.docker.internal did not resolve; skipping"
    else
        IFS=',' read -ra MAPS <<< "${CLAUDE_TO_HOST_PORTS}"
        for map in "${MAPS[@]}"; do
            map="$(echo "$map" | xargs)"; [[ -z "$map" ]] && continue
            proto="${map##*/}"; [[ "$proto" == "$map" ]] && proto="tcp"
            spec="${map%/*}"; gwport="${spec%%:*}"; hostport="${spec##*:}"
            log "forward claude->gw:${gwport} -> host:${hostport}/${proto} (host ${HOST_IP})"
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

iptables -A FORWARD -i "${INT_IF}" -m limit --limit 5/min \
    -j LOG --log-prefix "[gateway] DROP egress: " --log-level 6

# --- dnsmasq: resolver + ipset auto-population ---
{
    echo "user=root"
    echo "interface=${INT_IF}"
    echo "bind-interfaces"
    echo "listen-address=${GATEWAY_INTERNAL_IP}"
    echo "no-resolv"
    echo "no-hosts"
    for s in ${UPSTREAM_DNS}; do echo "server=${s}"; done
    if [[ -f "${ALLOWLIST_FILE}" ]]; then
        while read -r domain; do
            domain="${domain%%#*}"; domain="$(echo "$domain" | xargs)"
            [[ -z "$domain" ]] && continue
            echo "ipset=/${domain}/allowlist"
        done < "${ALLOWLIST_FILE}"
    fi
} > /etc/dnsmasq-gateway.conf

log "starting dnsmasq"
dnsmasq --conf-file=/etc/dnsmasq-gateway.conf --keep-in-foreground &
DNSMASQ_PID=$!

# Periodic re-resolution so rotating CDN IPs stay reachable.
( while true; do sleep 300; resolve_allowlist; done ) &

log "gateway ready"
wait "${DNSMASQ_PID}"
