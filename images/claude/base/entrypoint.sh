#!/usr/bin/env bash
#
# Claude container entrypoint.
#
# Runs as root just long enough to wire up networking, then drops to the
# unprivileged `claude` user for the (interactive) foreground process. Shells
# opened later with `docker exec` inherit the configured netns and env.
#
set -euo pipefail
log() { printf '[claude] %s\n' "$*" >&2; }

GATEWAY_IP="${GATEWAY_IP:-10.100.0.2}"
CLAUDE_IP="${CLAUDE_IP:-10.100.0.3}"
CLAUDE_TO_HOST_PORTS="${CLAUDE_TO_HOST_PORTS:-}"
CLAUDE_TO_HOST_LABELS="${CLAUDE_TO_HOST_LABELS:-}"

# `docker exec -u claude` lands here too; nothing privileged to do.
if [[ "$(id -u)" -ne 0 ]]; then exec "$@"; fi

# --- Networking: DNS + default route via the gateway firewall ---
# `no-aaaa` (glibc 2.36+) makes the stub resolver suppress ALL AAAA lookups, so
# getaddrinfo/Node/curl/git only ever get IPv4 addresses. The gateway NATs IPv4
# only and there is no IPv6 route out, so this avoids hanging on IPv6 attempts.
if [[ -w /etc/resolv.conf ]]; then
    printf 'nameserver %s\noptions no-aaaa ndots:0\n' "${GATEWAY_IP}" > /etc/resolv.conf || true
fi
if ip route show default | grep -q .; then
    ip route replace default via "${GATEWAY_IP}"
else
    ip route add default via "${GATEWAY_IP}"
fi
log "default route -> ${GATEWAY_IP}"

# --- Make forwarded host services reachable via localhost ---
# Each forwarded TCP service gets a REAL local listener: socat binds
# 127.0.0.1:HOSTPORT and proxies to the gateway (GATEWAY_IP:GWPORT), which
# forwards on to the docker host. The point is discoverability - the port shows
# up in `ss -tlnp` / `lsof -i` / `netstat`, and the socat command line names the
# gateway target, so the port is unmistakably "in use". (The old approach DNAT'd
# loopback packets in netfilter with no bound socket, so an occupied port looked
# free to anything that enumerates listeners.) socat makes an ordinary outbound
# connection to the gateway, so no route_localnet/SNAT trick is needed for TCP.
#
# UDP has no listen state and socat can't fork it cleanly, so UDP services keep
# the loopback-DNAT path: route_localnet (set via --sysctl in start.sh) lets the
# 127.0.0.1 packet egress eth0 and the SNAT rewrites its source so replies route
# back. A forwarded service is also recorded in a manifest (below) for agents
# that read context rather than probe sockets.
MANIFEST_DIR=/etc/claude-sandbox
MANIFEST="${MANIFEST_DIR}/host-services"
if [[ -n "${CLAUDE_TO_HOST_PORTS}" ]]; then
    mkdir -p "${MANIFEST_DIR}"
    {
        echo "# Host services reachable from inside this sandbox."
        echo "# Forwarded to services on the Docker HOST; connect via localhost:PORT."
        echo "# TCP ports have a real listener (see: ss -tlnp)."
    } > "${MANIFEST}"

    # hostport -> human label, from CLAUDE_TO_HOST_LABELS ("HOSTPORT=label,...").
    declare -A LABELS=()
    if [[ -n "${CLAUDE_TO_HOST_LABELS}" ]]; then
        IFS=',' read -ra LS <<< "${CLAUDE_TO_HOST_LABELS}"
        for l in "${LS[@]}"; do
            l="$(echo "$l" | xargs)"; [[ -z "$l" ]] && continue
            LABELS["${l%%=*}"]="${l#*=}"
        done
    fi

    IFS=',' read -ra MAPS <<< "${CLAUDE_TO_HOST_PORTS}"
    for map in "${MAPS[@]}"; do
        map="$(echo "$map" | xargs)"; [[ -z "$map" ]] && continue
        proto="${map##*/}"; [[ "$proto" == "$map" ]] && proto="tcp"
        spec="${map%/*}"; gwport="${spec%%:*}"; hostport="${spec##*:}"
        label="${LABELS[$hostport]:-(unlabeled)}"
        if [[ "$proto" == "udp" ]]; then
            log "localhost:${hostport}/udp -> gw:${gwport} -> host (DNAT)"
            iptables -t nat -A OUTPUT -p udp -d 127.0.0.1 --dport "${hostport}" \
                -j DNAT --to-destination "${GATEWAY_IP}:${gwport}"
            iptables -t nat -A POSTROUTING -p udp -d "${GATEWAY_IP}" \
                --dport "${gwport}" -j SNAT --to-source "${CLAUDE_IP}"
        else
            log "localhost:${hostport}/tcp -> gw:${gwport} -> host (socat listener)"
            socat "TCP-LISTEN:${hostport},fork,reuseaddr,bind=127.0.0.1" \
                  "TCP:${GATEWAY_IP}:${gwport}" >/dev/null 2>&1 &
        fi
        printf 'localhost:%-7s -> host:%-7s %-4s %s\n' \
            "${hostport}" "${hostport}" "${proto}" "${label}" >> "${MANIFEST}"
    done

    # Surface the manifest to context-reading agents: an env var (captured into
    # the login-shell env dump below) and a line in the shell MOTD.
    export CLAUDE_SANDBOX_HOST_SERVICES="${MANIFEST}"
    {
        echo "Forwarded host services (reach via localhost:PORT) are listed in"
        echo "  ${MANIFEST}"
        echo "TCP services listen on 127.0.0.1 - see 'ss -tlnp'."
    } > /etc/motd 2>/dev/null || true
fi

# --- Export the container environment to login shells ---
# A `bash -l` login shell can reset PATH via /etc/profile; snapshot the
# container env (PATH with the toolchain, CLAUDE_CONFIG_DIR, proxy vars, your
# app vars from --env-file) so interactive and `docker exec` shells match.
ENV_DUMP=/etc/profile.d/10-container-env.sh
{
    echo '# Auto-generated by the entrypoint; container env for login shells.'
    while IFS= read -r -d '' kv; do
        name="${kv%%=*}"; val="${kv#*=}"
        case "$name" in
            PWD|OLDPWD|SHLVL|_|TERM|HOSTNAME|HOME) continue ;;
        esac
        printf 'export %s=%q\n' "$name" "$val"
    done < <(env -0)
} > "${ENV_DUMP}"
chmod 0644 "${ENV_DUMP}"

# Best-effort wait for the gateway's DNS forwarder (confirms egress is up).
for _ in $(seq 1 10); do
    getent hosts api.anthropic.com >/dev/null 2>&1 && { log "egress ready"; break; }
    sleep 1
done

log "ready; running as claude: $*"
exec gosu claude "$@"
