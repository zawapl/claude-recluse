#!/usr/bin/env bash
#
# Node Claude sandbox.
#
# It derives the Node image name, builds it on demand FROM the base image, then starts
# Docker with the Node image and a DEDICATED named volume for the npm (~/.npm) cache.
#
# Usage (all start.sh options accepted):
#   images/claude/node/run.sh --mount ~/code/app:/workspace/app --publish 3000:3000
#
set -eo pipefail

# On Git Bash / MSYS (Windows), stop the shell from rewriting Unix-looking
# arguments when invoking the native docker.exe; we convert paths ourselves.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HERE"; while [[ "$ROOT" != "/" && ! -f "$ROOT/scripts/build.sh" ]]; do ROOT="$(dirname "$ROOT")"; done

BASE_IMAGE="${BASE_IMAGE:-claude-recluse:latest}"
NODE_IMAGE="${NODE_IMAGE:-claude-recluse-$(basename "$HERE"):latest}"

# Build the Node image if it isn't present yet. scripts/build.sh ensures the
# gateway + base images exist first (it skips any already built), so the
# FROM ${BASE_IMAGE} resolves.
"$ROOT/scripts/build.sh"
if ! docker image inspect "$NODE_IMAGE" >/dev/null 2>&1; then
    printf '\033[1;34m==>\033[0m %s\n' "Building image ($NODE_IMAGE)"
    # Under Git Bash/MSYS the build context needs Windows form (/c/x -> C:/x).
    CONTEXT="$HERE"; command -v cygpath >/dev/null 2>&1 && CONTEXT="$(cygpath -m "$HERE")"
    docker build --build-arg "BASE_IMAGE=$BASE_IMAGE" -t "$NODE_IMAGE" "$CONTEXT"
fi

exec "$ROOT/scripts/start.sh" \
    --image "$NODE_IMAGE" \
    --volume "claude-recluse-node-npm:/home/claude/.npm" \
    --volume "claude-recluse-node-pnpm:/home/claude/.pnpm-store" \
    "$@"
