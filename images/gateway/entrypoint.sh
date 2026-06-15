#!/usr/bin/env bash
#
# Gateway entrypoint - runs as the long-running, UNPRIVILEGED owner of the
# shared network namespace.
#
# Its only job is to expose forwarded host services on loopback so the agent
# (which shares this netns) can reach them as `localhost:HOSTPORT`: each TCP
# service gets a real socat listener bound to 127.0.0.1, proxying to the docker
# host (host.docker.internal:HOSTPORT). The listener shows up in `ss -tlnp`
# inside the agent (same netns), so the port is unmistakably "in use".
#
# All firewalling is done by the separate `firewall-init.sh` invocation (run
# with NET_ADMIN, then exits). This process holds no capabilities.
#
set -euo pipefail
log() { printf '[gateway] %s\n' "$*" >&2; }

CLAUDE_TO_HOST_PORTS="${CLAUDE_TO_HOST_PORTS:-}"
HOST_ALIAS="${HOST_ALIAS:-host.docker.internal}"

if [[ -n "${CLAUDE_TO_HOST_PORTS}" ]]; then
    IFS=',' read -ra MAPS <<< "${CLAUDE_TO_HOST_PORTS}"
    for map in "${MAPS[@]}"; do
        map="$(echo "$map" | xargs)"; [[ -z "$map" ]] && continue
        proto="${map##*/}"; [[ "$proto" == "$map" ]] && proto="tcp"
        # Format "GWPORT:HOSTPORT" - GWPORT is legacy (the agent now reaches the
        # service directly on localhost:HOSTPORT), so we listen on HOSTPORT.
        spec="${map%/*}"; hostport="${spec##*:}"
        if [[ "$proto" == "udp" ]]; then
            log "localhost:${hostport}/udp -> ${HOST_ALIAS}:${hostport} (socat)"
            socat "UDP4-LISTEN:${hostport},fork,reuseaddr,bind=127.0.0.1" \
                  "UDP4:${HOST_ALIAS}:${hostport}" >/dev/null 2>&1 &
        else
            log "localhost:${hostport}/tcp -> ${HOST_ALIAS}:${hostport} (socat)"
            socat "TCP-LISTEN:${hostport},fork,reuseaddr,bind=127.0.0.1" \
                  "TCP:${HOST_ALIAS}:${hostport}" >/dev/null 2>&1 &
        fi
    done
fi

log "gateway ready (netns owner; unprivileged)"
exec sleep infinity
