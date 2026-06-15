#!/usr/bin/env bash
#
# Installs the sandbox firewall in the gateway's network namespace.
#
# Run ONCE at launch in a throwaway container that joins the gateway netns
# (`--network container:<gateway>`) with NET_ADMIN + NET_RAW (both required by
# iptables), then exits. After it exits no container in the sandbox holds
# NET_ADMIN, so the rules are immutable from
# inside the agent.
#
# Policy (deny-by-default, TCP-only egress)
# -----------------------------------------
#   * Egress is deny-by-default: only TCP to the public internet is allowed (plus
#     DNS). We do NOT filter WHICH external hosts the agent reaches, but non-TCP
#     egress (arbitrary UDP, ICMP/ping, ...) is dropped. HTTP/HTTPS/git/package
#     managers are all TCP and work normally; HTTP/3 (QUIC, UDP 443) is blocked
#     but clients transparently fall back to TCP.
#   * The agent may reach the DOCKER HOST / private LAN ONLY on the explicitly
#     forwarded host-service ports (CLAUDE_TO_HOST_PORTS). Everything else toward
#     the host/LAN - and CGNAT/multicast/reserved ranges - is dropped.
#   * Inbound is dropped except loopback, established replies, DNS, and the
#     published agent ports (HOST_TO_CLAUDE_PORTS).
#   * IPv6 is dropped entirely.
#
set -euo pipefail
log() { printf '[firewall] %s\n' "$*" >&2; }

CLAUDE_TO_HOST_PORTS="${CLAUDE_TO_HOST_PORTS:-}"   # GWPORT:HOSTPORT[/proto],...
HOST_TO_CLAUDE_PORTS="${HOST_TO_CLAUDE_PORTS:-}"   # HOSTPORT:CLAUDEPORT[/proto],...
HOST_ALIAS="${HOST_ALIAS:-host.docker.internal}"

# --- IPv6: full deny ---
ip6tables -P INPUT   DROP 2>/dev/null || true
ip6tables -P OUTPUT  DROP 2>/dev/null || true
ip6tables -P FORWARD DROP 2>/dev/null || true
ip6tables -F 2>/dev/null || true

# --- IPv4: deny by default ---
iptables -P INPUT   DROP
iptables -P OUTPUT  DROP
iptables -P FORWARD DROP
iptables -F
# Do NOT flush the nat table - Docker's embedded DNS (127.0.0.11) depends on it.

# --- Loopback (also covers socat localhost listeners and embedded DNS) ---
iptables -A INPUT  -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT

# --- Established / related ---
iptables -A INPUT  -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# --- DNS to whatever resolver resolv.conf names (Docker's embedded DNS) ---
DNS_IP="$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf 2>/dev/null || true)"
if [[ -n "${DNS_IP}" ]]; then
    log "allow DNS -> ${DNS_IP}"
    iptables -A OUTPUT -p udp --dport 53 -d "${DNS_IP}" -j ACCEPT
    iptables -A OUTPUT -p tcp --dport 53 -d "${DNS_IP}" -j ACCEPT
else
    log "WARN: no nameserver in /etc/resolv.conf; DNS may be blocked"
fi

# --- Published agent ports (host -> claude): allow inbound new connections ---
if [[ -n "${HOST_TO_CLAUDE_PORTS}" ]]; then
    IFS=',' read -ra MAPS <<< "${HOST_TO_CLAUDE_PORTS}"
    for map in "${MAPS[@]}"; do
        map="$(echo "$map" | xargs)"; [[ -z "$map" ]] && continue
        proto="${map##*/}"; [[ "$proto" == "$map" ]] && proto="tcp"
        spec="${map%/*}"; claudeport="${spec##*:}"
        log "allow inbound ${proto}/${claudeport} (published agent port)"
        iptables -A INPUT -p "${proto}" --dport "${claudeport}" -j ACCEPT
    done
fi

# --- Allowed host services (claude -> host): must come BEFORE the LAN drop ---
HOST_IP="$(getent ahostsv4 "${HOST_ALIAS}" 2>/dev/null | awk '{print $1; exit}' || true)"
if [[ -n "${CLAUDE_TO_HOST_PORTS}" ]]; then
    if [[ -z "${HOST_IP}" ]]; then
        log "WARN: CLAUDE_TO_HOST_PORTS set but ${HOST_ALIAS} did not resolve; skipping"
    else
        IFS=',' read -ra MAPS <<< "${CLAUDE_TO_HOST_PORTS}"
        for map in "${MAPS[@]}"; do
            map="$(echo "$map" | xargs)"; [[ -z "$map" ]] && continue
            proto="${map##*/}"; [[ "$proto" == "$map" ]] && proto="tcp"
            spec="${map%/*}"; hostport="${spec##*:}"
            log "allow claude -> host:${hostport}/${proto} (${HOST_IP})"
            iptables -A OUTPUT -p "${proto}" -d "${HOST_IP}" --dport "${hostport}" -j ACCEPT
        done
    fi
fi

# --- Block the docker host / private LAN / non-public ranges --------------
# (Everything not explicitly allowed above. CGNAT and multicast/reserved are
# included so "public internet" really means public.)
[[ -n "${HOST_IP}" ]] && iptables -A OUTPUT -d "${HOST_IP}" -j DROP
for net in \
    10.0.0.0/8 \
    172.16.0.0/12 \
    192.168.0.0/16 \
    169.254.0.0/16 \
    100.64.0.0/10 \
    224.0.0.0/4 \
    240.0.0.0/4; do
    iptables -A OUTPUT -d "${net}" -j DROP
done

# --- Egress to the public internet: TCP only ------------------------------
# Deny-by-default means anything not matched here (arbitrary UDP, ICMP, ...) is
# dropped. DNS (UDP/TCP 53) and any forwarded host services were allowed above.
iptables -A OUTPUT -p tcp -j ACCEPT

log "firewall installed (deny-by-default; TCP-only public egress)"
