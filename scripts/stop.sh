#!/usr/bin/env bash
# Stop a sandbox instance: remove its containers and bridge network. Named
# volumes (auth, sessions, caches) are shared across instances and always kept.
#   scripts/stop.sh <instance-id>   # stop that instance
#   scripts/stop.sh                 # stop the sole running instance
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker

# resolve_instance picks the requested id, or the sole running one, and dies with
# a listing when the choice is ambiguous (none / several running).
id="$(resolve_instance "${1:-}")"
instance_names "$id"

log "Removing instance $id"
docker rm -f "$CLAUDE_NAME" "$FWINIT_NAME" "$GATEWAY_NAME" >/dev/null 2>&1 || true
docker network rm "$NET_NAME" >/dev/null 2>&1 || true
log "Stopped."
