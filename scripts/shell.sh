#!/usr/bin/env bash
# Open another login shell in a running Claude instance (via docker exec).
# Useful for a second terminal, or to enter an instance started with --detach.
#   scripts/shell.sh <instance-id>   # enter that instance
#   scripts/shell.sh                 # enter the sole running instance
set -eo pipefail

# On Git Bash / MSYS (Windows), stop the shell from auto-rewriting Unix-looking
# arguments when it invokes the native docker.exe.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

# Agent container name prefix + labels.
CLAUDE_PREFIX="${CLAUDE_PREFIX:-claude-recluse-agent}"
LABEL_INSTANCE="claude.recluse.instance"
LABEL_ROLE="claude.recluse.role"

die() { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "'docker' is required but not installed."

# Resolve the target instance: the requested id ($1), or the sole running one;
# fail with a listing when the choice is ambiguous (none / several running).
id="${1:-}"
if [[ -z "$id" ]]; then
    # ids of instances whose agent container is currently running.
    # Capture docker's stderr too: under `set -eo pipefail` a failing `docker ps`
    # would otherwise abort the script silently.
    if ! listing="$(docker ps --filter "label=${LABEL_ROLE}=agent" \
        --format "{{.Label \"${LABEL_INSTANCE}\"}}" 2>&1)"; then
        die "'docker ps' failed:"$'\n'"$listing"
    fi
    found="$(printf '%s\n' "$listing" | sed '/^$/d' | sort -u)"

    count="$(printf '%s\n' "$found" | sed '/^$/d' | grep -c . || true)"

    case "$count" in
        1) id="$found" ;;
        0) die "No running sandbox instances found. Start one with a run.sh / start.sh." ;;
        *) die "Multiple instances are running; pass the instance id (e.g. shell.sh <id>). Running:"$'\n'"$(printf '%s\n' "$found" | sed 's/^/  - /')" ;;
    esac
fi

CLAUDE_NAME="${CLAUDE_PREFIX}-${id}"

running="$(docker inspect -f '{{.State.Running}}' "$CLAUDE_NAME" 2>/dev/null || true)"
[[ "$running" == "true" ]] || die "Container '$CLAUDE_NAME' is not running. Start it first (e.g. with a language run.sh --detach)."
exec docker exec -it "$CLAUDE_NAME" bash -l
