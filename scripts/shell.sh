#!/usr/bin/env bash
# Open another login shell in the running Claude container (via docker exec).
# Useful for a second terminal, or to enter a container started with --detach.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker
docker inspect "$CLAUDE_NAME" >/dev/null 2>&1 \
    || die "Container '$CLAUDE_NAME' is not running. Start it first."
exec docker exec -it "$CLAUDE_NAME" bash -l "$@"
