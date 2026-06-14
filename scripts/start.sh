#!/usr/bin/env bash
#
# Generic launcher for a Claude sandbox container.
#
# Brings up the gateway firewall + a Claude container, wires the container's
# egress through the gateway, forwards the requested ports, mounts the
# requested directories, and finally OPENS AN SSH SESSION into the container
# (where you run `claude` and authenticate interactively).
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
#   --host-services FILE      File of "GWPORT:HOSTPORT[/proto]" (agent -> host services)
#   --volume NAME:PATH        Named volume to mount (e.g. caches). Repeatable.
#   --env    FILE             App env file passed to the container (--env-file)
#   --ssh-port N              Host port for SSH (default: 2222)
#   --name NAME               Container name (default: claude-agent)
#   --no-open                 Start everything but don't open the SSH session
#
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker

IMAGE="$BASE_IMAGE"
SSH_PORT=2222
OPEN_SSH=1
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
        --volume)        VOLUME_SPECS+=("$2"); shift 2 ;;
        --env)           ENV_FILE="$2"; shift 2 ;;
        --ssh-port)      SSH_PORT="$2"; shift 2 ;;
        --name)          CLAUDE_NAME="$2"; shift 2 ;;
        --no-open)       OPEN_SSH=0; shift ;;
        -h|--help)       sed -n '2,30p' "$0"; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
done

[[ -n "$ENV_FILE" && ! -f "$ENV_FILE" ]] && die "env file not found: $ENV_FILE"

ensure_image "$GATEWAY_IMAGE"
ensure_image "$IMAGE"
ensure_key
ensure_networks

# --- Assemble docker arguments ------------------------------------------------
# SSH is just another host->claude forward (host:SSH_PORT -> claude:22).
PORT_SPECS+=("${SSH_PORT}:22/tcp")

declare -a PUBLISH=()        # -p flags on the gateway
h2c_join=""                  # HOST_TO_CLAUDE_PORTS env for the gateway
for spec in "${PORT_SPECS[@]}"; do
    proto="${spec##*/}"; [[ "$proto" == "$spec" ]] && proto="tcp"
    pair="${spec%/*}"; hp="${pair%%:*}"; cp="${pair##*:}"
    PUBLISH+=(-p "${hp}:${hp}/${proto}")
    h2c_join+="${hp}:${cp}/${proto},"
done
h2c_join="${h2c_join%,}"

c2h_join=""                  # CLAUDE_TO_HOST_PORTS env for the gateway
for spec in "${HOSTSVC_SPECS[@]}"; do
    proto="${spec##*/}"; [[ "$proto" == "$spec" ]] && proto="tcp"
    pair="${spec%/*}"; gw="${pair%%:*}"; hp="${pair##*:}"
    c2h_join+="${gw}:${hp}/${proto},"
done
c2h_join="${c2h_join%,}"

declare -a MOUNTS=()         # -v flags on the claude container
for spec in "${MOUNT_SPECS[@]}"; do
    spec="${spec/#\~/$HOME}"
    host="${spec%%:*}"
    # Resolve relative host paths against the current working directory.
    case "$host" in /*) ;; *) host="$(cd "$(dirname "$host")" 2>/dev/null && pwd)/$(basename "$host")" || die "bad mount path: $spec" ;; esac
    rest="${spec#*:}"
    MOUNTS+=(-v "${host}:${rest}")
done
for spec in "${VOLUME_SPECS[@]}"; do MOUNTS+=(-v "$spec"); done

# --- (Re)create the gateway ---------------------------------------------------
log "Starting gateway"
docker rm -f "$GATEWAY_NAME" >/dev/null 2>&1 || true
docker run -d --name "$GATEWAY_NAME" \
    --network "$NET_EXTERNAL" \
    --cap-add NET_ADMIN --cap-add NET_RAW \
    --sysctl net.ipv4.ip_forward=1 \
    --add-host host.docker.internal:host-gateway \
    --restart unless-stopped \
    "${PUBLISH[@]}" \
    -e "GATEWAY_INTERNAL_IP=$GATEWAY_IP" \
    -e "CLAUDE_IP=$CLAUDE_IP" \
    -e "INTERNAL_SUBNET=$SUBNET" \
    -e "UPSTREAM_DNS=$UPSTREAM_DNS" \
    -e "ALLOWLIST_FILE=/etc/gateway/allowlist.txt" \
    -e "HOST_TO_CLAUDE_PORTS=$h2c_join" \
    -e "CLAUDE_TO_HOST_PORTS=$c2h_join" \
    -v "$ROOT/config/allowlist.txt:/etc/gateway/allowlist.txt:ro" \
    "$GATEWAY_IMAGE" >/dev/null
docker network connect --ip "$GATEWAY_IP" "$NET_INTERNAL" "$GATEWAY_NAME"

# --- (Re)create the claude container ------------------------------------------
log "Starting claude container ($IMAGE)"
docker rm -f "$CLAUDE_NAME" >/dev/null 2>&1 || true
docker run -d --name "$CLAUDE_NAME" \
    --network "$NET_INTERNAL" --ip "$CLAUDE_IP" \
    --cap-add NET_ADMIN \
    --dns "$GATEWAY_IP" \
    --restart unless-stopped \
    -e "GATEWAY_IP=$GATEWAY_IP" \
    ${ENV_FILE:+--env-file "$ENV_FILE"} \
    "${MOUNTS[@]}" \
    -v claude-config:/home/claude/.claude \
    -v "${SSH_KEY}.pub:/run/claude/authorized_keys.pub:ro" \
    "$IMAGE" >/dev/null

# --- Persist run state for ssh.sh / stop.sh -----------------------------------
cat > "$STATE_FILE" <<EOF
SSH_PORT=$SSH_PORT
SSH_KEY=$SSH_KEY
IMAGE=$IMAGE
CLAUDE_NAME=$CLAUDE_NAME
GATEWAY_NAME=$GATEWAY_NAME
EOF

# --- Wait for SSH then connect ------------------------------------------------
log "Waiting for SSH on localhost:${SSH_PORT}"
for _ in $(seq 1 60); do
    (exec 3<>"/dev/tcp/localhost/${SSH_PORT}") 2>/dev/null && { exec 3>&- 3<&-; break; }
    sleep 1
done

SSH_OPTS=(-i "$SSH_KEY" -p "$SSH_PORT"
          -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)

if [[ "$OPEN_SSH" -eq 1 ]]; then
    log "Connecting. Inside the container, run 'claude' and log in the first time."
    exec ssh "${SSH_OPTS[@]}" claude@localhost
else
    log "Sandbox is up. Connect with:  scripts/ssh.sh"
fi
