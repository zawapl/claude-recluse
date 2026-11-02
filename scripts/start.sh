#!/usr/bin/env bash
#
# Generic launcher for a Claude sandbox container.
#
# Brings up three roles:
#   1. gateway      - long-running, owns the shared network namespace. Runs
#                     UNPRIVILEGED (non-root, --cap-drop ALL, read-only).
#   2. firewall-init - short-lived; joins the gateway netns with NET_ADMIN +
#                     NET_RAW (both needed by iptables), installs the firewall,
#                     then exits. The only privileged step.
#   3. claude agent - joins the gateway netns (--network container:gateway). Runs
#                     UNPRIVILEGED (non-root, --cap-drop ALL, no NET_ADMIN,
#                     no-new-privileges, read-only root fs). This is where you
#                     work; run `claude` and authenticate the first time.
#
# Interactive mode attaches a shell in the agent; exiting it tears the gateway
# down. Persisted volumes (auth, sessions, caches) survive.
#
# Each launch is an independent instance with an auto-allocated id; its gateway,
# agent and bridge are named *-<id>, so several can run in parallel (the only
# clash to avoid is reusing a published host port). The id is printed at startup
# and is how scripts/stop.sh and scripts/shell.sh target this instance.
#
# Usage:
#   scripts/start.sh [--config-file FILE] [options]
#
# Options (repeatable ones can be given multiple times):
#   -i / --image IMG                      Claude image to run (default: base image)
#   -m / --mount  HOST:CONTAINER[:ro]     Bind-mount into the agent. Repeatable.
#   -p / --publish HOSTPORT:CLAUDEPORT[/proto]   Publish an agent port to the host. Repeatable.
#   -t / --tunnel  GWPORT:HOSTPORT[/proto][|label]  Tunnel a host service into the agent. Repeatable.
#   -v / --volume NAME:PATH               Named volume to mount (e.g. caches). Repeatable.
#   -e / --env    KEY=VALUE               Inject an env var into the agent. Repeatable.
#   -c / --config-file FILE               YAML config file providing defaults for any of
#                                         the above. Repeatable; later files and inline
#                                         flags win on scalars, lists accumulate.
#   -H / --hosts-entry HOSTNAME:IP        Add a custom /etc/hosts entry in the agent. Repeatable.
#   -d / --detach                         Run in the background instead of attaching; enter
#                                         later with scripts/shell.sh, stop with stop.sh.
#                                         Note: detached containers do NOT auto-restart - the
#                                         firewall is installed once at launch, so after a
#                                         host/Docker restart you must re-run this launcher.
#
# Config file format (YAML, see examples/config.yaml):
#   image: my-image
#   detach: true
#   env:
#     - KEY=VALUE              # individual env vars (same as --env)
#   mounts:
#     - ~/code/app:/workspace/app
#   publish:
#     - 3000:3000
#   tunnels:
#     - 5432:5432|postgres
#   volumes:
#     - my-cache:/home/claude/.cache
#   host_entries:
#     - myserver:192.168.1.100
#
# Default env vars for the agent container are read from .env at the repo
# root, if present (gitignored; copy .env.example to get started). -e flags
# and config-file env: entries are applied after, so they override .env.
#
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
# Core image names. Language images (claude-recluse-java/rust/node) own their
# image name and build logic in images/claude/<lang>/run.sh.
GATEWAY_IMAGE="${GATEWAY_IMAGE:-claude-recluse-gateway:latest}"
BASE_IMAGE="${BASE_IMAGE:-claude-recluse:latest}"

# Per-instance resource name prefixes; the instance id is appended at runtime so
# parallel launches never collide. Each instance gets its own user-defined bridge
# (claude-recluse-net-<id>) - required for Docker's embedded DNS (127.0.0.11),
# which the agent relies on for name resolution.
GATEWAY_PREFIX="${GATEWAY_PREFIX:-claude-recluse-gateway}"
FWINIT_PREFIX="${FWINIT_PREFIX:-claude-recluse-firewall-init}"
CLAUDE_PREFIX="${CLAUDE_PREFIX:-claude-recluse-agent}"
NET_PREFIX="${NET_PREFIX:-claude-recluse-net}"
HOST_ALIAS="${HOST_ALIAS:-host.docker.internal}"

# Run the agent as the invoking host user (override via environment) so files it
# writes into bind-mounts are owned by you, not a hardcoded 1000. These default
# to the same values build.sh bakes into the image, so the running uid matches
# the one that owns $HOME and the named-volume seed directories.
CLAUDE_UID="${CLAUDE_UID:-$(id -u)}"
CLAUDE_GID="${CLAUDE_GID:-$(id -g)}"

# Docker label keys used to discover instances and their roles.
LABEL_INSTANCE="claude.recluse.instance"
LABEL_ROLE="claude.recluse.role"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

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

# Ensure a core image exists, building it via scripts/build.sh if missing.
# Language images are built ahead of time by their own (self-contained) run.sh,
# so by the time start.sh asks they already exist.
ensure_image() {
    local img="$1"
    docker image inspect "$img" >/dev/null 2>&1 && return 0
    case "$img" in
        "$GATEWAY_IMAGE"|"$BASE_IMAGE") "$ROOT/scripts/build.sh" ;;
        *) die "Image '$img' not found and no build rule is defined for it. Build it with images/claude/<lang>/run.sh." ;;
    esac
}

load_config_file() {
    local cfg_file="$1" section="" key="" value="" item=""
    [[ -f "$cfg_file" ]] || die "Config file not found: $cfg_file"
    while IFS= read -r line; do
        line="${line%$'\r'}"    # strip Windows CR
        line="${line%%#*}"      # strip inline comments
        line="${line%"${line##*[! ]}"}"  # rtrim
        [[ -z "$line" ]] && continue

        if [[ "$line" =~ ^([a-z_]+):[[:space:]]*(.*) ]]; then
            key="${BASH_REMATCH[1]}" value="${BASH_REMATCH[2]}" section="$key"
            case "$key" in
                image)  [[ -n "$value" ]] && IMAGE="$value" ;;
                detach) [[ "$value" == "true" || "$value" == "yes" || "$value" == "1" ]] && DETACH=1 ;;
                env|mounts|publish|tunnels|volumes|host_entries) ;;
                *) die "Unknown config key '$key' in $cfg_file" ;;
            esac
        elif [[ "$line" =~ ^[[:space:]]+-[[:space:]]+(.*) ]]; then
            item="${BASH_REMATCH[1]}"
            [[ -z "$item" ]] && continue
            case "$section" in
                env)          ENV_SPECS+=("$item") ;;
                mounts)       MOUNT_SPECS+=("$item") ;;
                publish)      PUBLISH_SPECS+=("$item") ;;
                tunnels)      TUNNEL_SPECS+=("$item") ;;
                volumes)      VOLUME_SPECS+=("$item") ;;
                host_entries) HOSTS_ENTRY_SPECS+=("$item") ;;
                *) die "Unexpected list item under '$section' in $cfg_file" ;;
            esac
        fi
    done < "$cfg_file"
}

command -v docker >/dev/null 2>&1 || die "'docker' is required but not installed."

IMAGE="$BASE_IMAGE"
DETACH=0
HOSTS_FILE=""
declare -a ENV_SPECS=() MOUNT_SPECS=() PUBLISH_SPECS=() TUNNEL_SPECS=() VOLUME_SPECS=() HOSTS_ENTRY_SPECS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -i|--image)        IMAGE="$2"; shift 2 ;;
        -m|--mount)        MOUNT_SPECS+=("$2"); shift 2 ;;
        -p|--publish)      PUBLISH_SPECS+=("$2"); shift 2 ;;
        -t|--tunnel)       TUNNEL_SPECS+=("$2"); shift 2 ;;
        -v|--volume)       VOLUME_SPECS+=("$2"); shift 2 ;;
        -e|--env)          [[ "$2" == *=* ]] || die "--env requires KEY=VALUE, got: $2"
                           ENV_SPECS+=("$2"); shift 2 ;;
        -H|--hosts-entry)  [[ "$2" == *:* ]] || die "--hosts-entry requires HOSTNAME:IP, got: $2"
                           HOSTS_ENTRY_SPECS+=("$2"); shift 2 ;;
        -c|--config-file)  load_config_file "$2"; shift 2 ;;
        -d|--detach)       DETACH=1; shift ;;
        -h|--help)         awk 'NR>1{if(/^[^#]/)exit; print}' "$0"; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
done

# Auto-allocate an instance id and derive all per-instance resource names, so
# parallel launches never collide. The id uses bash's $RANDOM to stay portable
# across macOS bash 3.2, Linux and Git Bash (no /dev/urandom).
INSTANCE="$(printf '%04x%04x' "$RANDOM" "$RANDOM")"
GATEWAY_NAME="${GATEWAY_PREFIX}-${INSTANCE}"
FWINIT_NAME="${FWINIT_PREFIX}-${INSTANCE}"
CLAUDE_NAME="${CLAUDE_PREFIX}-${INSTANCE}"
NET_NAME="${NET_PREFIX}-${INSTANCE}"
log "Instance: $INSTANCE  (stop: scripts/stop.sh $INSTANCE)"

ensure_image "$GATEWAY_IMAGE"
ensure_image "$IMAGE"

# Create this instance's bridge network if it does not already exist.
docker network inspect "$NET_NAME" >/dev/null 2>&1 || {
    log "Creating network $NET_NAME"
    docker network create --driver bridge \
        --label "${LABEL_INSTANCE}=${INSTANCE}" \
        "$NET_NAME" >/dev/null
}

# --- Teardown + traps ---------------------------------------------------------
# Remove this instance's containers + bridge (volumes are shared and kept).
# Idempotent, so it's safe whether it fires once or twice. Installed as an EXIT
# trap from here on - the earliest point the network/gateway can exist - so ANY
# exit cleans up: a set -e error, a signal, or the normal end of an interactive
# session. The signal traps just convert the signal into an exit so the single
# EXIT handler does the work (and the exit status reflects the signal).
# Caveats: SIGKILL / host crash / Docker restart can't be trapped - recover those
# leftovers with `scripts/stop.sh --all`. Detached mode clears the trap below so
# the instance it just launched is left running.
teardown() {
    log "Stopping sandbox (volumes are kept)"
    docker rm -f "$CLAUDE_NAME" "$GATEWAY_NAME" >/dev/null 2>&1 || true
    docker network rm "$NET_NAME" >/dev/null 2>&1 || true
    [[ -n "$HOSTS_FILE" ]] && rm -f "$HOSTS_FILE" 2>/dev/null || true
}

trap teardown EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# --- Assemble forwarding specs ------------------------------------------------
declare -a PUBLISH=()        # -p flags on the gateway (host -> claude)
h2c_join=""                  # HOST_TO_CLAUDE_PORTS (firewall: which inbound ports to allow)
for spec in "${PUBLISH_SPECS[@]}"; do
    proto="${spec##*/}"; [[ "$proto" == "$spec" ]] && proto="tcp"
    pair="${spec%/*}"; hp="${pair%%:*}"; cp="${pair##*:}"
    # The agent listens on CLAUDEPORT inside the (shared) netns, so publish the
    # host port straight to it - no DNAT hop is needed any more.
    PUBLISH+=(-p "${hp}:${cp}/${proto}")
    h2c_join+="${hp}:${cp}/${proto},"
done
h2c_join="${h2c_join%,}"

c2h_join=""                  # CLAUDE_TO_HOST_PORTS (gateway socat + firewall egress allow)
c2h_labels=""                # CLAUDE_TO_HOST_LABELS (agent manifest only): HOSTPORT=label
for spec in "${TUNNEL_SPECS[@]}"; do
    # Optional human label after a '|' (kept out of the gateway-facing string).
    # '#' can't be the separator: it would be stripped as a comment in YAML.
    label=""
    [[ "$spec" == *"|"* ]] && { label="${spec##*|}"; spec="${spec%%|*}"; }
    spec="$(echo "$spec" | xargs)"; label="$(echo "$label" | xargs)"
    [[ -z "$spec" ]] && continue
    proto="${spec##*/}"; [[ "$proto" == "$spec" ]] && proto="tcp"
    pair="${spec%/*}"; gw="${pair%%:*}"; hp="${pair##*:}"
    c2h_join+="${gw}:${hp}/${proto},"
    [[ -n "$label" ]] && c2h_labels+="${hp}=${label},"
done
c2h_join="${c2h_join%,}"
c2h_labels="${c2h_labels%,}"

declare -a MOUNTS=()         # -v flags on the claude container
for spec in "${MOUNT_SPECS[@]}"; do
    spec="${spec/#\~/$HOME}"
    # Split HOST:CONTAINER[:ro] on the colon that separates host from container.
    # A Windows host path starts with a drive letter (C:/... or C:\...), so its
    # first colon is part of the path - keep it and split on the next colon.
    if [[ "$spec" =~ ^[A-Za-z]:[\\/] ]]; then
        after="${spec:2}"                  # drop the "C:" drive prefix
        host="${spec:0:2}${after%%:*}"     # "C:" + path up to the next colon
        rest="${after#*:}"
    else
        host="${spec%%:*}"
        rest="${spec#*:}"
    fi
    # Resolve the host side to an absolute path (handles ".", "./", "../x").
    if [[ "$host" != /* && "$host" != [A-Za-z]:* ]]; then
        if [[ -d "$host" ]]; then
            host="$(cd "$host" && pwd)"
        else
            host="$(cd "$(dirname "$host")" 2>/dev/null && pwd)/$(basename "$host")" \
                || die "bad mount path: $spec"
        fi
    fi
    # Under Git Bash/MSYS, hand Docker a Windows path (C:/Users/...), not /c/...
    host="$(to_docker_path "$host")"
    MOUNTS+=(-v "${host}:${rest}")
done
for spec in "${VOLUME_SPECS[@]}"; do MOUNTS+=(-v "$spec"); done

# If custom host entries are specified, generate a hosts file and bind-mount it.
# --hosts-entry entries can't be passed via Docker's --add-host because that flag
# is rejected when sharing another container's network namespace (--network
# container:...), so we pre-generate the file on the host instead.
# The file is cleaned up by teardown().
if [[ ${#HOSTS_ENTRY_SPECS[@]} -gt 0 ]]; then
    HOSTS_FILE="/tmp/claude-recluse-hosts-${INSTANCE}"
    {
        printf '127.0.0.1\tlocalhost\n'
        printf '::1\t\tlocalhost ip6-localhost ip6-loopback\n'
        printf 'fe00::0\t\tip6-localnet\n'
        printf 'ff00::0\t\tip6-mcastprefix\n'
        printf 'ff02::1\t\tip6-allnodes\n'
        printf 'ff02::2\t\tip6-allrouters\n'
        for spec in "${HOSTS_ENTRY_SPECS[@]}"; do
            host="${spec%%:*}"
            ip="${spec#*:}"
            printf '%s\t%s\n' "$ip" "$host"
        done
    } > "$HOSTS_FILE"
    MOUNTS+=(-v "$(to_docker_path "$HOSTS_FILE"):/etc/hosts:ro")
fi

# Default env vars for the agent container come from .env at the repo root
# (gitignored; see .env.example) so they're overridable per-checkout without
# editing this script. --env/-e flags and config-file `env:` entries are
# appended after, so they win over .env on duplicate keys (docker run applies
# -e flags in order, last one wins).
declare -a ENV_ARGS=()
ENV_FILE="$ROOT/.env"
if [[ -f "$ENV_FILE" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"            # strip Windows CR
        line="${line%%#*}"              # strip comments
        line="${line%"${line##*[! ]}"}" # rtrim
        [[ -z "$line" ]] && continue
        ENV_ARGS+=(-e "$line")
    done < "$ENV_FILE"
fi
for spec in "${ENV_SPECS[@]}"; do ENV_ARGS+=(-e "$spec"); done

# --- Start the gateway: unprivileged owner of the shared network namespace ----
log "Starting gateway"
docker rm -f "$GATEWAY_NAME" >/dev/null 2>&1 || true
docker run -d --name "$GATEWAY_NAME" \
    --label "${LABEL_INSTANCE}=${INSTANCE}" \
    --label "${LABEL_ROLE}=gateway" \
    --network "$NET_NAME" \
    --user 65532:65532 \
    --cap-drop ALL \
    --cap-add NET_BIND_SERVICE \
    --security-opt no-new-privileges:true \
    --read-only \
    --tmpfs /tmp:rw,nosuid,nodev,size=16m \
    --tmpfs /run:rw,nosuid,nodev,size=8m \
    --sysctl net.ipv6.conf.all.disable_ipv6=1 \
    --sysctl net.ipv6.conf.default.disable_ipv6=1 \
    "${PUBLISH[@]}" \
    -e "CLAUDE_TO_HOST_PORTS=$c2h_join" \
    -e "HOST_ALIAS=$HOST_ALIAS" \
    "$GATEWAY_IMAGE" >/dev/null

# host.docker.internal is resolved via Docker's embedded DNS (Docker Desktop
# provides it on user-defined networks), so we don't need to copy the gateway's
# /etc/hosts into the netns-sharing containers - bind-mounting that file fails
# on Docker Desktop/WSL2 anyway (the HostsPath lives in the VM).

# --- Install the firewall in the gateway netns; this container then exits ------
log "Installing firewall"
docker rm -f "$FWINIT_NAME" >/dev/null 2>&1 || true
if ! docker run --rm --name "$FWINIT_NAME" \
        --label "${LABEL_INSTANCE}=${INSTANCE}" \
        --label "${LABEL_ROLE}=firewall-init" \
        --network "container:${GATEWAY_NAME}" \
        --cap-drop ALL --cap-add NET_ADMIN --cap-add NET_RAW \
        --security-opt no-new-privileges:true \
        -e "CLAUDE_TO_HOST_PORTS=$c2h_join" \
        -e "HOST_TO_CLAUDE_PORTS=$h2c_join" \
        -e "HOST_ALIAS=$HOST_ALIAS" \
        "$GATEWAY_IMAGE" /usr/local/bin/firewall-init.sh; then
    die "firewall-init failed; aborting"   # the EXIT trap tears the gateway + network down
fi

# --- Agent container arguments (unprivileged, hardened, read-only) ------------
declare -a CLAUDE_ARGS=(
    --name "$CLAUDE_NAME"
    --label "${LABEL_INSTANCE}=${INSTANCE}"
    --label "${LABEL_ROLE}=agent"
    --network "container:${GATEWAY_NAME}"
    --user "${CLAUDE_UID}:${CLAUDE_GID}"
    --cap-drop ALL
    --security-opt no-new-privileges:true
    --read-only
    --tmpfs "/tmp:rw,nosuid,size=512m,mode=1777"
    --tmpfs "/run:rw,nosuid,size=64m,mode=1777"
    --tmpfs "/etc/claude-recluse:rw,nosuid,size=1m,mode=1777"
    # Writable $HOME on the read-only rootfs. Persistent state and caches are
    # layered on top as named volumes (.claude, .m2, .npm, .cargo/registry, ...);
    # everything else in HOME is scratch and was already ephemeral (--rm).
    --tmpfs "/home/claude:rw,nosuid,size=512m,mode=1777"
    "${ENV_ARGS[@]}"
    "${MOUNTS[@]}"
    -v claude-recluse-config:/home/claude/.claude
    -e "CLAUDE_TO_HOST_PORTS=$c2h_join"
    -e "CLAUDE_TO_HOST_LABELS=$c2h_labels"
)

docker rm -f "$CLAUDE_NAME" >/dev/null 2>&1 || true

if [[ "$DETACH" -eq 1 ]]; then
    # Background: container runs its default CMD (sleep infinity).
    log "Starting claude container detached ($IMAGE)"
    docker run -d "${CLAUDE_ARGS[@]}" "$IMAGE" >/dev/null
    log "Detached. Enter a shell with:  scripts/shell.sh $INSTANCE"
    log "Stop it with:                  scripts/stop.sh $INSTANCE"
    # Keep the instance running: don't let the EXIT trap tear down what we detached.
    trap - EXIT INT TERM HUP
    exit 0
fi

# Interactive: attach to the agent. When this returns - or the script is signalled
# - the EXIT trap installed above tears the sandbox down (volumes are kept).
docker run -it --rm "${CLAUDE_ARGS[@]}" "$IMAGE" claude --dangerously-skip-permissions
