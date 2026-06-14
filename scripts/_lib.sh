#!/usr/bin/env bash
# Shared helpers for the Claude sandbox scripts. Sourced, not executed.
# Note: nounset (-u) is intentionally NOT set - macOS ships bash 3.2, where
# expanding an empty array under `set -u` aborts the script.
set -eo pipefail

# On Git Bash / MSYS (Windows), stop the shell from auto-rewriting Unix-looking
# arguments (e.g. /workspace, the host:container ':' separator) when it invokes
# the native docker.exe. We convert host paths ourselves via to_docker_path().
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# --- Names & defaults (override via environment) ------------------------------
GATEWAY_IMAGE="${GATEWAY_IMAGE:-claude-sandbox-gateway:latest}"
BASE_IMAGE="${BASE_IMAGE:-claude-sandbox:latest}"
JAVA_IMAGE="${JAVA_IMAGE:-claude-sandbox-java:latest}"
RUST_IMAGE="${RUST_IMAGE:-claude-sandbox-rust:latest}"
NODE_IMAGE="${NODE_IMAGE:-claude-sandbox-node:latest}"

GATEWAY_NAME="${GATEWAY_NAME:-claude-gateway}"
CLAUDE_NAME="${CLAUDE_NAME:-claude-agent}"

NET_INTERNAL="${NET_INTERNAL:-claude-internal}"
NET_EXTERNAL="${NET_EXTERNAL:-claude-external}"
SUBNET="${SUBNET:-10.100.0.0/24}"
GATEWAY_IP="${GATEWAY_IP:-10.100.0.2}"
CLAUDE_IP="${CLAUDE_IP:-10.100.0.3}"
UPSTREAM_DNS="${UPSTREAM_DNS:-1.1.1.1 8.8.8.8}"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not installed."; }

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

# --- Image builds -------------------------------------------------------------
build_gateway() {
    log "Building gateway image ($GATEWAY_IMAGE)"
    docker build -t "$GATEWAY_IMAGE" "$(to_docker_path "$ROOT/images/gateway")"
}
build_base() {
    log "Building base claude image ($BASE_IMAGE)"
    docker build -t "$BASE_IMAGE" "$(to_docker_path "$ROOT/images/claude/base")"
}
build_java() {
    docker image inspect "$BASE_IMAGE" >/dev/null 2>&1 || build_base
    log "Building java image ($JAVA_IMAGE)"
    docker build --build-arg "BASE_IMAGE=$BASE_IMAGE" -t "$JAVA_IMAGE" "$(to_docker_path "$ROOT/images/claude/java")"
}
build_rust() {
    docker image inspect "$BASE_IMAGE" >/dev/null 2>&1 || build_base
    log "Building rust image ($RUST_IMAGE)"
    docker build --build-arg "BASE_IMAGE=$BASE_IMAGE" -t "$RUST_IMAGE" "$(to_docker_path "$ROOT/images/claude/rust")"
}
build_node() {
    docker image inspect "$BASE_IMAGE" >/dev/null 2>&1 || build_base
    log "Building node image ($NODE_IMAGE)"
    docker build --build-arg "BASE_IMAGE=$BASE_IMAGE" -t "$NODE_IMAGE" "$(to_docker_path "$ROOT/images/claude/node")"
}

# Ensure an image exists, building it if we know how.
ensure_image() {
    local img="$1"
    docker image inspect "$img" >/dev/null 2>&1 && return 0
    case "$img" in
        "$GATEWAY_IMAGE") build_gateway ;;
        "$BASE_IMAGE")    build_base ;;
        "$JAVA_IMAGE")    build_java ;;
        "$RUST_IMAGE")    build_rust ;;
        "$NODE_IMAGE")    build_node ;;
        *) die "Image '$img' not found and no build rule is defined for it." ;;
    esac
}

# --- Networks -----------------------------------------------------------------
ensure_networks() {
    docker network inspect "$NET_EXTERNAL" >/dev/null 2>&1 \
        || { log "Creating network $NET_EXTERNAL"; docker network create "$NET_EXTERNAL" >/dev/null; }

    # The internal network must NOT be a Docker `--internal` network: on Docker
    # Desktop/WSL2 that drops gateway-routed (off-subnet) frames at the host
    # bridge, so the container can't reach the internet through the gateway.
    # Instead use a normal bridge with NAT disabled - the container still has no
    # direct internet (no masquerade + its default route is the gateway), but
    # forwarded frames actually reach the gateway. Auto-migrate an old one.
    if docker network inspect "$NET_INTERNAL" >/dev/null 2>&1 \
       && [[ "$(docker network inspect -f '{{.Internal}}' "$NET_INTERNAL" 2>/dev/null)" == "true" ]]; then
        log "Migrating $NET_INTERNAL off --internal (Docker Desktop routing fix)"
        docker rm -f "$GATEWAY_NAME" "$CLAUDE_NAME" >/dev/null 2>&1 || true
        docker network rm "$NET_INTERNAL" >/dev/null 2>&1 || true
        if docker network inspect "$NET_INTERNAL" >/dev/null 2>&1; then
            die "Could not remove the old '--internal' network '$NET_INTERNAL' (something is still attached). Run:  docker rm -f \$(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' $NET_INTERNAL) ; docker network rm $NET_INTERNAL  then retry."
        fi
    fi
    docker network inspect "$NET_INTERNAL" >/dev/null 2>&1 || {
        log "Creating network $NET_INTERNAL (no-NAT bridge)"
        docker network create \
            --opt com.docker.network.bridge.enable_ip_masquerade=false \
            --subnet "$SUBNET" "$NET_INTERNAL" >/dev/null
    }
}

# --- File list parsing --------------------------------------------------------
# Echo non-comment, non-blank, trimmed lines of a file (if it exists).
read_list() {
    local f="$1"; [[ -f "$f" ]] || return 0
    sed 's/#.*//' "$f" | sed 's/[[:space:]]\+$//; s/^[[:space:]]\+//' | grep -v '^$' || true
}
