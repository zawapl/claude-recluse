#!/usr/bin/env bash
#
# Java Claude sandbox. Lives next to the Java Dockerfile.
#
# Thin wrapper over scripts/start.sh: selects the Java image and attaches
# DEDICATED named volumes for the Maven (~/.m2) and Gradle (~/.gradle) caches,
# kept separate from the Claude session/auth volume.
#
# Usage (all start.sh options accepted):
#   images/claude/java/run.sh --mounts ./mounts.txt --ports ./ports.txt --env ./app.env
#   images/claude/java/run.sh --mount ~/code/app:/workspace/app --port 8080:8080
#
set -eo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HERE"; while [[ "$ROOT" != "/" && ! -f "$ROOT/scripts/_lib.sh" ]]; do ROOT="$(dirname "$ROOT")"; done
source "$ROOT/scripts/_lib.sh"

JAVA_IMAGE="$(lang_image_name "$HERE")"
ensure_lang_image "$HERE" "$JAVA_IMAGE"   # build the Java image if it isn't present yet

exec "$ROOT/scripts/start.sh" \
    --image "$JAVA_IMAGE" \
    --volume "claude-java-m2:/home/claude/.m2" \
    --volume "claude-java-gradle:/home/claude/.gradle" \
    "$@"