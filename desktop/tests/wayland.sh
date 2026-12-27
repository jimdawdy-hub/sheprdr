#!/usr/bin/env bash
set -euo pipefail
case ${1:-kwin} in
    kwin) ;;
    *) echo "Expected kwin" >&2; exit 2 ;;
esac
exec "$(dirname "$0")/sandbox.sh" "${2:-desktop/build}" wayland "${3:-bothTiles}"
