#!/usr/bin/env bash
#
# Generic launcher for a Claude sandbox container.
#
# Starts the gateway firewall (background service), then runs the Claude
# container INTERACTIVELY in the foreground with `docker run -it` and drops you
# straight into a shell. Run `claude` there and authenticate the first time.
# When you exit the shell the Claude container is removed and the gateway is
# torn down; persisted volumes (auth, sessions, caches) survive.
#
# Usage:
#   scripts/start.sh --image IMG [options]
#
# Options (repeatable ones can be given multiple times):
#   --image IMG               Claude image to run (default: base image)
#   --mounts FILE             File of "HOST:CONTAINER[:ro]" lines to bind-mount
#   --mount  HOST:CONTAINER[:ro]   Single bind mount (inline)
#   --ports  FILE             File of "HOSTPORT:CLAUDEPORT[/proto]" (expose agent ports)
#   --port   HOSTPORT:CLAUDEPORT[/proto]   Single exposed port (inline)
#   --host-services FILE      File of "GWPORT:HOSTPORT[/proto][|label]" (agent -> host services)
#   --host-service GWPORT:HOSTPORT[/proto][|label]   Single host service (inline)
#   --volume NAME:PATH        Named volume to mount (e.g. caches). Repeatable.
#   --env    FILE             App env file passed to the container (--env-file)
#   --name NAME               Container name (default: claude-agent)
#   --detach                  Run in the background instead of attaching; enter
#                             later with scripts/shell.sh, stop with stop.sh
#
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker

IMAGE="$BASE_IMAGE"
DETACH=0
ENV_FILE=""
declare -a MOUNT_SPECS=() PORT_SPECS=() HOSTSVC_SPECS=() VOLUME_SPECS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --image)         IMAGE="$2"; shift 2 ;;
        --mounts)        while IFS= read -r l; do MOUNT_SPECS+=("$l"); done < <(read_list "$2"); shift 2 ;;
        --mount)         MOUNT_SPECS+=("$2"); shift 2 ;;
        --ports)         while IFS= read -r l; do PORT_SPECS+=("$l"); done < <(read_list "$2"); shift 2 ;;
        --port)          PORT_SPECS+=("$2"); shift 2 ;;
        --host-services) while IFS= read -r l; do HOSTSVC_SPECS+=("$l"); done < <(read_list "$2"); shift 2 ;;
        --host-service)  HOSTSVC_SPECS+=("$2"); shift 2 ;;
        --volume)        VOLUME_SPECS+=("$2"); shift 2 ;;
        --env)           ENV_FILE="$2"; shift 2 ;;
        --name)          CLAUDE_NAME="$2"; shift 2 ;;
        --detach|-d)     DETACH=1; shift ;;
        -h|--help)       sed -n '2,27p' "$0"; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
done

[[ -n "$ENV_FILE" && ! -f "$ENV_FILE" ]] && die "env file not found: $ENV_FILE"
# Pass docker an absolute, Windows-friendly path under Git Bash/MSYS.
[[ -n "$ENV_FILE" ]] && ENV_FILE="$(to_docker_path "$(cd "$(dirname "$ENV_FILE")" && pwd)/$(basename "$ENV_FILE")")"

ensure_image "$GATEWAY_IMAGE"
ensure_image "$IMAGE"
ensure_networks

# --- Assemble docker arguments ------------------------------------------------
declare -a PUBLISH=()        # -p flags on the gateway (host -> claude)
h2c_join=""                  # HOST_TO_CLAUDE_PORTS env for the gateway
for spec in "${PORT_SPECS[@]}"; do
    proto="${spec##*/}"; [[ "$proto" == "$spec" ]] && proto="tcp"
    pair="${spec%/*}"; hp="${pair%%:*}"; cp="${pair##*:}"
    PUBLISH+=(-p "${hp}:${hp}/${proto}")
    h2c_join+="${hp}:${cp}/${proto},"
done
h2c_join="${h2c_join%,}"

c2h_join=""                  # CLAUDE_TO_HOST_PORTS env for the gateway (clean)
c2h_labels=""                # CLAUDE_TO_HOST_LABELS env (claude only): HOSTPORT=label
for spec in "${HOSTSVC_SPECS[@]}"; do
    # Optional human label after a '|' (kept out of the gateway-facing string).
    # '#' can't be the separator: read_list strips it as a comment in files.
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

declare -a CLAUDE_ARGS=(
    --name "$CLAUDE_NAME"
    --network "$NET_INTERNAL" --ip "$CLAUDE_IP"
    --cap-add NET_ADMIN
    --dns "$GATEWAY_IP"
    --sysctl net.ipv6.conf.all.disable_ipv6=1
    --sysctl net.ipv6.conf.default.disable_ipv6=1
    --sysctl net.ipv4.conf.all.route_localnet=1
    -e "GATEWAY_IP=$GATEWAY_IP"
    -e "CLAUDE_IP=$CLAUDE_IP"
    -e "CLAUDE_TO_HOST_PORTS=$c2h_join"
    -e "CLAUDE_TO_HOST_LABELS=$c2h_labels"
    ${ENV_FILE:+--env-file "$ENV_FILE"}
    "${MOUNTS[@]}"
    -v claude-config:/home/claude/.claude
)

# --- Start the gateway (background service) -----------------------------------
# In detached mode the agent container gets --restart unless-stopped, so the
# gateway needs it too; otherwise a host/Docker restart brings the agent back
# with no working network. Interactive mode tears the gateway down on exit.
GW_RESTART=(); [[ "$DETACH" -eq 1 ]] && GW_RESTART=(--restart unless-stopped)
log "Starting gateway"
docker rm -f "$GATEWAY_NAME" >/dev/null 2>&1 || true
docker run -d --name "$GATEWAY_NAME" \
    "${GW_RESTART[@]}" \
    --network "$NET_EXTERNAL" \
    --cap-add NET_ADMIN --cap-add NET_RAW \
    --sysctl net.ipv4.ip_forward=1 \
    --add-host host.docker.internal:host-gateway \
    "${PUBLISH[@]}" \
    -e "GATEWAY_INTERNAL_IP=$GATEWAY_IP" \
    -e "CLAUDE_IP=$CLAUDE_IP" \
    -e "INTERNAL_SUBNET=$SUBNET" \
    -e "UPSTREAM_DNS=$UPSTREAM_DNS" \
    -e "HOST_TO_CLAUDE_PORTS=$h2c_join" \
    -e "CLAUDE_TO_HOST_PORTS=$c2h_join" \
    "$GATEWAY_IMAGE" >/dev/null
docker network connect --ip "$GATEWAY_IP" "$NET_INTERNAL" "$GATEWAY_NAME"

docker rm -f "$CLAUDE_NAME" >/dev/null 2>&1 || true

if [[ "$DETACH" -eq 1 ]]; then
    # Background: container runs its default CMD (sleep infinity).
    log "Starting claude container detached ($IMAGE)"
    docker run -d --restart unless-stopped "${CLAUDE_ARGS[@]}" "$IMAGE" >/dev/null
    log "Detached. Enter a shell with:  scripts/shell.sh"
    log "Stop it with:                  scripts/stop.sh"
    exit 0
fi

# Interactive: attach to a login shell. Exiting it ends the session, and the
# gateway is torn down afterwards (volumes are kept).
teardown() {
    log "Stopping gateway (volumes are kept)"
    docker rm -f "$GATEWAY_NAME" >/dev/null 2>&1 || true
}
trap teardown EXIT INT TERM

docker run -it --rm "${CLAUDE_ARGS[@]}" "$IMAGE" claude
