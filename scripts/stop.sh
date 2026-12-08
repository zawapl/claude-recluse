#!/usr/bin/env bash
# Stop a sandbox instance: remove its containers and bridge network. Named
# volumes (auth, sessions, caches) are shared across instances and always kept.
#   scripts/stop.sh <instance-id>   # stop that instance
#   scripts/stop.sh                 # stop the sole running instance
#   scripts/stop.sh --all           # remove EVERY sandbox instance, incl. orphans
#                                     (gateways/networks left by an un-trappable
#                                      kill of start.sh - SIGKILL, host crash, ...)
set -eo pipefail

# On Git Bash / MSYS (Windows), stop the shell from auto-rewriting Unix-looking
# arguments when it invokes the native docker.exe.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

# Per-instance name prefixes + labels.
GATEWAY_PREFIX="${GATEWAY_PREFIX:-claude-recluse-gateway}"
FWINIT_PREFIX="${FWINIT_PREFIX:-claude-recluse-firewall-init}"
CLAUDE_PREFIX="${CLAUDE_PREFIX:-claude-recluse-agent}"
NET_PREFIX="${NET_PREFIX:-claude-recluse-net}"
LABEL_INSTANCE="claude.recluse.instance"
LABEL_ROLE="claude.recluse.role"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "'docker' is required but not installed."

id="${1:-}"

# --all: sweep every sandbox instance, keyed on our labels rather than on the
# run state, so it also reaps orphans - a gateway + bridge whose start.sh was
# killed with a signal it couldn't trap (SIGKILL), or left behind by a host /
# Docker daemon restart. Containers go first so their networks have no endpoints.
if [[ "$id" == "--all" ]]; then
    log "Removing all sandbox instances (incl. orphans)"
    cids="$(docker ps -aq --filter "label=${LABEL_INSTANCE}" 2>/dev/null || true)"
    [[ -n "$cids" ]] && docker rm -f $cids >/dev/null 2>&1 || true
    nids="$(docker network ls -q --filter "label=${LABEL_INSTANCE}" 2>/dev/null || true)"
    [[ -n "$nids" ]] && docker network rm $nids >/dev/null 2>&1 || true
    log "Stopped all."
    exit 0
fi

# Resolve the target instance: the requested id ($1), or the sole running one;
# fail with a listing when the choice is ambiguous (none / several running).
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
        *) die "Multiple instances are running; pass the instance id (e.g. stop.sh <id>). Running:"$'\n'"$(printf '%s\n' "$found" | sed 's/^/  - /')" ;;
    esac
fi

log "Removing instance $id"
docker rm -f "${CLAUDE_PREFIX}-${id}" "${FWINIT_PREFIX}-${id}" "${GATEWAY_PREFIX}-${id}" >/dev/null 2>&1 || true
docker network rm "${NET_PREFIX}-${id}" >/dev/null 2>&1 || true
log "Stopped."
