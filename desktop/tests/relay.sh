#!/usr/bin/env bash
# Inside the loopback-only sandbox, run the original guest relay locally.
# Accept only the exact command generated for the disposable X11 owner.
set -eu
test "${!#}" = 'exec "$HOME/.local/bin/cliphub-linux" relay x11 fixture 73747564696f 1048576'
exec /client/cliphub-linux relay x11 fixture 73747564696f 1048576
