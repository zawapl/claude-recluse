#!/usr/bin/env bash
# Stop a sandbox instance: remove its containers and bridge network. Named
# volumes (auth, sessions, caches) are shared across instances and always kept.
#   scripts/stop.sh <instance-id>   # stop that instance
#   scripts/stop.sh                 # stop the sole running instance
set -eo pipefail

# On Git Bash / MSYS (Windows), stop the shell from auto-rewriting Unix-looking
# arguments when it invokes the native docker.exe.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

# Per-instance name prefixes + labels (must match _lib.sh defaults).
GATEWAY_PREFIX="${GATEWAY_PREFIX:-claude-gateway}"
FWINIT_PREFIX="${FWINIT_PREFIX:-claude-firewall-init}"
CLAUDE_PREFIX="${CLAUDE_PREFIX:-claude-agent}"
NET_PREFIX="${NET_PREFIX:-claude-net}"
LABEL_INSTANCE="claude.sandbox.instance"
LABEL_ROLE="claude.sandbox.role"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "'docker' is required but not installed."

# Resolve the target instance: the requested id ($1), or the sole running one;
# fail with a listing when the choice is ambiguous (none / several running).
id="${1:-}"
if [[ -z "$id" ]]; then
    # ids of instances whose agent container is currently running.
    found="$(docker ps --filter "label=${LABEL_ROLE}=agent" \
        --format "{{index .Labels \"${LABEL_INSTANCE}\"}}" 2>/dev/null \
        | sed '/^$/d' | sort -u)"

    count="$(printf '%s\n' "$found" | sed '/^$/d' | grep -c . || true)"

    case "$count" in
        1) id="$found" ;;
        0) die "No running sandbox instances found. Start one with a run.sh / start.sh." ;;
        *) die "Multiple instances are running; pass the instance id (e.g. stop.sh <id>). Running:"$'\n'"$(printf '%s\n' "$found" | sed 's/^/  - /')" ;;
    esac
fi

log "Removing instance $id"
docker rm -f "${CLAUDE_PREFIX}-${id}" "${FWINIT_PREFIX}-${id}" "${GATEWAY_PREFIX}-${id}" >/dev/null 2>&1 || true
docker network rm "${NET_PREFIX}-${id}" >/dev/null 2>&1 || true
log "Stopped."
