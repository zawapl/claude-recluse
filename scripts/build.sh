#!/usr/bin/env bash
# Build sandbox images.
#   scripts/build.sh            # gateway + base
#   scripts/build.sh all        # gateway + base + java + rust + node
#   scripts/build.sh gateway|base|java|rust|node
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
need docker

case "${1:-default}" in
    default) build_gateway; build_base ;;
    all)     build_gateway; build_base; build_java; build_rust; build_node ;;
    gateway) build_gateway ;;
    base)    build_base ;;
    java)    build_java ;;
    rust)    build_rust ;;
    node)    build_node ;;
    *) die "Usage: build.sh [default|all|gateway|base|java|rust|node]" ;;
esac
log "Done."
