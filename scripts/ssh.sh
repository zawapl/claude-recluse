#!/usr/bin/env bash
# Re-open an SSH session into the running Claude container.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
[[ -f "$STATE_FILE" ]] || die "No running sandbox found (missing $STATE_FILE). Start one first."
# shellcheck disable=SC1090
source "$STATE_FILE"
exec ssh -i "$SSH_KEY" -p "$SSH_PORT" \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    claude@localhost "$@"
