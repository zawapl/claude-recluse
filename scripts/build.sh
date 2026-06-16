#!/usr/bin/env bash
# Build the core sandbox images: both the gateway and the base claude image.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker

log "Building gateway image ($GATEWAY_IMAGE)"
docker build -t "$GATEWAY_IMAGE" "$(to_docker_path "$ROOT/images/gateway")"

log "Building base claude image ($BASE_IMAGE)"
docker build -t "$BASE_IMAGE" "$(to_docker_path "$ROOT/images/claude/base")"

log "Done."
