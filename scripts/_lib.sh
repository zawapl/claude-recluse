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
# Language images (claude-sandbox-java/rust/node) are NOT defined here: each
# language owns its image name and build logic in images/claude/<lang>/build.sh,
# which uses the generic build_lang_image helper below.

# Multiple sandboxes can run in parallel. Each is an "instance" identified by a
# short id; the gateway, firewall-init, agent and network names are all derived
# from it (see instance_names below), so concurrent instances never collide.
# These are name *prefixes*; the per-instance suffix is appended at runtime.
GATEWAY_PREFIX="${GATEWAY_PREFIX:-claude-gateway}"
FWINIT_PREFIX="${FWINIT_PREFIX:-claude-firewall-init}"
CLAUDE_PREFIX="${CLAUDE_PREFIX:-claude-agent}"

# Each instance gets its own user-defined bridge (claude-net-<id>). The gateway
# owns the netns; the agent and the one-shot firewall-init join it with
# `--network container:<gateway>`. A user-defined (named) bridge - not the
# default one - is required for Docker's embedded DNS (127.0.0.11), which the
# agent relies on for name resolution.
NET_PREFIX="${NET_PREFIX:-claude-net}"
HOST_ALIAS="${HOST_ALIAS:-host.docker.internal}"

# Docker label keys used to discover instances and their roles. Containers and
# the per-instance network carry LABEL_INSTANCE=<id>; containers also carry
# LABEL_ROLE (gateway|firewall-init|agent).
LABEL_INSTANCE="claude.sandbox.instance"
LABEL_ROLE="claude.sandbox.role"

# Generate a short, collision-resistant instance id. Uses bash's $RANDOM so it
# stays portable across macOS bash 3.2, Linux and Git Bash (no /dev/urandom).
gen_instance_id() { printf '%04x%04x' "$RANDOM" "$RANDOM"; }

# Derive all per-instance resource names from an instance id. Sets the globals
# the scripts use: INSTANCE, GATEWAY_NAME, FWINIT_NAME, CLAUDE_NAME, NET_NAME.
instance_names() {
    INSTANCE="$1"
    GATEWAY_NAME="${GATEWAY_PREFIX}-${INSTANCE}"
    FWINIT_NAME="${FWINIT_PREFIX}-${INSTANCE}"
    CLAUDE_NAME="${CLAUDE_PREFIX}-${INSTANCE}"
    NET_NAME="${NET_PREFIX}-${INSTANCE}"
}

# List ids of instances whose agent container is currently running.
running_instances() {
    docker ps --filter "label=${LABEL_ROLE}=agent" \
        --format "{{index .Labels \"${LABEL_INSTANCE}\"}}" 2>/dev/null \
        | sed '/^$/d' | sort -u
}

# Resolve which instance a command should act on. With an explicit id ($1), use
# it. Otherwise pick the sole running instance, or fail with a listing when the
# choice is ambiguous (none / several). On success, calls instance_names and
# prints the chosen id; on failure, calls die.
resolve_instance() {
    local want="$1"
    if [[ -n "$want" ]]; then instance_names "$want"; printf '%s\n' "$want"; return 0; fi
    local found count
    found="$(running_instances)"
    count="$(printf '%s\n' "$found" | sed '/^$/d' | grep -c . || true)"
    case "$count" in
        1) instance_names "$found"; printf '%s\n' "$found" ;;
        0) die "No running sandbox instances found. Start one with a run.sh / start.sh." ;;
        *) die "Multiple instances are running; pass the instance id (e.g. stop.sh <id>). Running:"$'\n'"$(printf '%s\n' "$found" | sed 's/^/  - /')" ;;
    esac
}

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
# The core gateway + base images are built by scripts/build.sh, which always
# rebuilds both. The auto-build paths below shell out to it when an image is
# missing, so there is a single place that knows how to build them.
BUILD_SCRIPT="$ROOT/scripts/build.sh"

# Default image name for a language directory (overridable per-language via an
# env var). images/claude/node -> $NODE_IMAGE or claude-sandbox-node:latest.
# Nothing language-specific is hard-coded: the name is derived from the dir, so
# every language image is built the same way.
lang_image_name() {
    local lang var val
    lang="$(basename "$1")"
    var="$(printf '%s' "$lang" | tr '[:lower:]' '[:upper:]')_IMAGE"
    val="${!var}"   # indirect: $JAVA_IMAGE / $RUST_IMAGE / $NODE_IMAGE if set
    printf '%s' "${val:-claude-sandbox-${lang}:latest}"
}

# Generic builder for a language image (FROM the base image), given its build
# context dir. Used by scripts/build.sh and by each language's run.sh, so the
# build path is shared and the language dirs only carry a Dockerfile + run.sh.
build_lang_image() {
    local dir="$1" image="${2:-$(lang_image_name "$1")}"
    docker image inspect "$BASE_IMAGE" >/dev/null 2>&1 || "$BUILD_SCRIPT"
    log "Building image ($image)"
    docker build --build-arg "BASE_IMAGE=$BASE_IMAGE" -t "$image" "$(to_docker_path "$dir")"
}

# Build a language image only if it is missing (run.sh launch path).
ensure_lang_image() {
    local dir="$1" image="${2:-$(lang_image_name "$1")}"
    docker image inspect "$image" >/dev/null 2>&1 || build_lang_image "$dir" "$image"
}

# Ensure an image exists, building it if we know how. The core gateway and base
# images are (re)built by scripts/build.sh; language images are built ahead of
# time by their own run.sh, so by the time start.sh asks they already exist.
ensure_image() {
    local img="$1"
    docker image inspect "$img" >/dev/null 2>&1 && return 0
    case "$img" in
        "$GATEWAY_IMAGE"|"$BASE_IMAGE") "$BUILD_SCRIPT" ;;
        *) die "Image '$img' not found and no build rule is defined for it. Build it with images/claude/<lang>/run.sh." ;;
    esac
}

# --- Network ------------------------------------------------------------------
ensure_network() {
    docker network inspect "$NET_NAME" >/dev/null 2>&1 || {
        log "Creating network $NET_NAME"
        docker network create --driver bridge \
            --label "${LABEL_INSTANCE}=${INSTANCE}" \
            "$NET_NAME" >/dev/null
    }
}

# --- File list parsing --------------------------------------------------------
# Echo non-comment, non-blank, trimmed lines of a file (if it exists).
read_list() {
    local f="$1"; [[ -f "$f" ]] || return 0
    sed 's/#.*//' "$f" | sed 's/[[:space:]]\+$//; s/^[[:space:]]\+//' | grep -v '^$' || true
}
