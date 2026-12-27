#!/usr/bin/env bash
# Run inside the test namespace and a new D-Bus session.
set -euo pipefail
test -e /run/sheprdr-test
export XDG_SESSION_TYPE=wayland
unset QT_QPA_PLATFORM
kwin_wayland --x11-display :71 --socket test-session --width 1536 --height 832 \
    --no-lockscreen --no-kactivities >/tmp/compositor.log 2>&1 &
compositor=$!
export WAYLAND_DISPLAY=test-session
for i in {1..150}; do
    output=$(xwininfo -root -tree | awk '/KDE Wayland Compositor/ {print $1}')
    if test -n "$output" && test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"; then break; fi
    kill -0 "$compositor" || break
    sleep .05
done
if ! test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" || test -z "$output"; then
    tail -30 /tmp/compositor.log >&2
    exit 1
fi
( for n in {1..150}; do
    if xdotool windowfocus "$output" mousemove --window "$output" 750 400 2>/dev/null; then exit 0; fi
    sleep .05
done ) &
export QT_QPA_PLATFORM=wayland
if [[ $1 == bothTiles ]]; then /client/wayland_test; fi
Xvfb :72 -ac -extension GLX -screen 0 1280x720x24 -nolisten tcp >/dev/null 2>&1 &
for n in {1..100}; do DISPLAY=:72 xdpyinfo >/dev/null 2>&1 && break; sleep .05; done
DISPLAY=:72 QT_QPA_PLATFORM=xcb /client/pattern >/dev/null 2>&1 &
exec /client/live_test "$1"
