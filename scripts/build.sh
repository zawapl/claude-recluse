#!/usr/bin/env bash
# Build the core sandbox images (gateway + base claude image), skipping any that
# are already present. Remove an image (docker rmi) to force a rebuild.
set -eo pipefail

# On Git Bash / MSYS (Windows), stop the shell from auto-rewriting Unix-looking
# arguments when it invokes the native docker.exe; we convert paths ourselves.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Core image names (override via environment).
GATEWAY_IMAGE="${GATEWAY_IMAGE:-claude-recluse-gateway:latest}"
BASE_IMAGE="${BASE_IMAGE:-claude-recluse:latest}"

# Bake the agent's uid/gid to match the invoking host user (override via
# environment) so files the agent writes into bind-mounts - and the named
# volumes it seeds from the image - are owned by you, not a hardcoded 1000.
# start.sh reads the same CLAUDE_UID/CLAUDE_GID defaults for its --user flag,
# so the running user matches what was baked here.
CLAUDE_UID="${CLAUDE_UID:-$(id -u)}"
CLAUDE_GID="${CLAUDE_GID:-$(id -g)}"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

# Convert a bind-mount host path to the form Docker expects. Under Git Bash/MSYS
# (Windows) this turns /c/Users/me/x into C:/Users/me/x; elsewhere it's a no-op.
to_docker_path() {
    local p="$1"
    if command -v cygpath >/dev/null 2>&1; then
        cygpath -m "$p"
    else
        printf '%s' "$p"
    fi
}

command -v docker >/dev/null 2>&1 || {
    printf '\033[1;31m[error]\033[0m %s\n' "'docker' is required but not installed." >&2
    exit 1
}

if docker image inspect "$GATEWAY_IMAGE" >/dev/null 2>&1; then
    log "Gateway image ($GATEWAY_IMAGE) already present, skipping"
else
    log "Building gateway image ($GATEWAY_IMAGE)"
    docker build -t "$GATEWAY_IMAGE" "$(to_docker_path "$ROOT/images/gateway")"
fi

if docker image inspect "$BASE_IMAGE" >/dev/null 2>&1; then
    log "Base claude image ($BASE_IMAGE) already present, skipping"
else
    log "Building base claude image ($BASE_IMAGE) as uid:gid ${CLAUDE_UID}:${CLAUDE_GID}"
    docker build \
        --build-arg "CLAUDE_UID=$CLAUDE_UID" \
        --build-arg "CLAUDE_GID=$CLAUDE_GID" \
        -t "$BASE_IMAGE" "$(to_docker_path "$ROOT/images/claude/base")"
fi
