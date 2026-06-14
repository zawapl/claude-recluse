#!/usr/bin/env bash
# Stop the sandbox. Keeps named volumes (auth, sessions, caches) by default.
#   scripts/stop.sh           # remove containers, keep volumes + networks
#   scripts/stop.sh --purge   # also remove networks and ALL sandbox volumes
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker

log "Removing containers"
docker rm -f "$CLAUDE_NAME" "$GATEWAY_NAME" >/dev/null 2>&1 || true
rm -f "$STATE_FILE"

if [[ "${1:-}" == "--purge" ]]; then
    warn "Purging networks and volumes (auth, sessions, and caches will be lost)"
    docker network rm "$NET_INTERNAL" "$NET_EXTERNAL" >/dev/null 2>&1 || true
    docker volume rm \
        claude-config \
        claude-java-m2 claude-java-gradle \
        claude-rust-cargo \
        claude-node-npm >/dev/null 2>&1 || true
fi
log "Stopped."
