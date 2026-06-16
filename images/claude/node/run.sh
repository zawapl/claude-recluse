#!/usr/bin/env bash
#
# Node Claude sandbox. Lives next to the Node Dockerfile.
#
# Selects the Node image and attaches a DEDICATED named volume for the npm
# cache (~/.npm), separate from the Claude session/auth volume.
#
# Usage (all start.sh options accepted):
#   images/claude/node/run.sh --mount ~/code/app:/workspace/app --port 3000:3000
#
set -eo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HERE"; while [[ "$ROOT" != "/" && ! -f "$ROOT/scripts/_lib.sh" ]]; do ROOT="$(dirname "$ROOT")"; done
source "$ROOT/scripts/_lib.sh"

NODE_IMAGE="$(lang_image_name "$HERE")"
ensure_lang_image "$HERE" "$NODE_IMAGE"   # build the Node image if it isn't present yet

exec "$ROOT/scripts/start.sh" \
    --image "$NODE_IMAGE" \
    --volume "claude-node-npm:/home/claude/.npm" \
    "$@"
