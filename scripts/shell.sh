#!/usr/bin/env bash
# Open another login shell in the running Claude container (via docker exec).
# Useful for a second terminal, or to enter a container started with --detach.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker
running="$(docker inspect -f '{{.State.Running}}' "$CLAUDE_NAME" 2>/dev/null || true)"
[[ "$running" == "true" ]] \
    || die "Container '$CLAUDE_NAME' is not running. Start it first (e.g. with a language run.sh --detach)."
exec docker exec -it "$CLAUDE_NAME" bash -l "$@"
