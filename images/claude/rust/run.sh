#!/usr/bin/env bash
#
# Rust Claude sandbox. Lives next to the Rust Dockerfile.
#
# Selects the Rust image and attaches a DEDICATED named volume for the cargo
# registry cache (~/.cargo/registry), separate from the Claude session/auth
# volume.
#
# Usage (all start.sh options accepted):
#   images/claude/rust/run.sh --mount ~/code/my-crate:/workspace/crate --port 8080:8080
#
set -eo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HERE"; while [[ "$ROOT" != "/" && ! -f "$ROOT/scripts/_lib.sh" ]]; do ROOT="$(dirname "$ROOT")"; done
source "$ROOT/scripts/_lib.sh"

RUST_IMAGE="$(lang_image_name "$HERE")"
ensure_lang_image "$HERE" "$RUST_IMAGE"   # build the Rust image if it isn't present yet

exec "$ROOT/scripts/start.sh" \
    --image "$RUST_IMAGE" \
    --volume "claude-rust-cargo:/home/claude/.cargo/registry" \
    "$@"
