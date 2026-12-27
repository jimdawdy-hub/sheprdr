#!/usr/bin/env bash
set -euo pipefail
exec "$(dirname "$0")/sandbox.sh" "${1:-desktop/build}" stream "${@:2}"
