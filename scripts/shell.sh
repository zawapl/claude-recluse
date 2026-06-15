#!/usr/bin/env bash
# Open another login shell in a running Claude instance (via docker exec).
# Useful for a second terminal, or to enter an instance started with --detach.
#   scripts/shell.sh <instance-id>   # enter that instance
#   scripts/shell.sh                 # enter the sole running instance
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker

# resolve_instance sets CLAUDE_NAME (and dies on an ambiguous/empty match).
resolve_instance "${1:-}" >/dev/null

running="$(docker inspect -f '{{.State.Running}}' "$CLAUDE_NAME" 2>/dev/null || true)"
[[ "$running" == "true" ]] \
    || die "Container '$CLAUDE_NAME' is not running. Start it first (e.g. with a language run.sh --detach)."
exec docker exec -it "$CLAUDE_NAME" bash -l
