#!/usr/bin/env bash
# Check the actual install tree both before and after makepkg strips binaries.
set -euo pipefail
root=$(realpath "${1:?Pass the staged package root}")
repo=$(cd "$(dirname "$0")/../.." && pwd -P)
prefix=$root/usr
app=$prefix/lib/sheprdr
menu=$prefix/share/applications/sheprdr.desktop
require() { test -s "$prefix/$1" || { echo "Missing $1" >&2; exit 1; }; }
require bin/sheprdr
test -x "$prefix/bin/sheprdr"
require lib/sheprdr/sheprdr-camera
test -x "$app/sheprdr-camera"
cmp "$repo/scripts/xrdp_camera.py" "$app/sheprdr-camera"
require lib/systemd/user/sheprdr-camera.service
grep -Fxq 'ExecStart=/usr/lib/sheprdr/sheprdr-camera --background' "$prefix/lib/systemd/user/sheprdr-camera.service"
if find "$root" -type l -name sheprdr-camera.service -print -quit | grep -q .; then
    echo "Camera receiver must be enabled by the user" >&2
    exit 1
fi
require share/applications/sheprdr.desktop
desktop-file-validate "$menu"
grep -Fxq 'Exec=/usr/bin/sheprdr %f' "$menu"
grep -Fxq 'Icon=sheprdr' "$menu"
! grep -q '^Path=' "$menu" || exit 1
require share/icons/hicolor/256x256/apps/sheprdr.png
require share/icons/hicolor/scalable/apps/sheprdr.svg
for name in sheprdr desktop freerdp moonlight-common-c enet nanors toml++ wayland hyprland-lock; do
    require "share/licenses/sheprdr/$name.txt"
done
for name in sheprdr sheprdr-moonlight-helper; do
    test -x "$app/$name"
    if env -u LD_LIBRARY_PATH -u LD_PRELOAD ldd "$app/$name" | grep -E 'not found|vendor/build'; then exit 1; fi
done
if [[ -d $repo/cliphub/cmd/cliphub-desktop ]]; then test -x "$app/cliphub-desktop"; fi
for library in freerdp3 freerdp-client3 winpr3; do
    require "lib/sheprdr/lib/lib$library.so.3"
    env -u LD_LIBRARY_PATH -u LD_PRELOAD ldd "$app/sheprdr" | grep -F "lib$library.so.3 => $app/lib/" >/dev/null
done
# FreeRDP can pick up sndio from the build machine even when the app
# plays audio through its own output. Check the actual ELF dependencies.
if readelf -d "$app"/lib/*.so.* "$app/sheprdr" "$app/sheprdr-moonlight-helper" |
        grep -F '[libsndio.so'; then
    echo "Unexpected sndio dependency" >&2
    exit 1
fi
if grep -rFal -- "$repo" "$prefix"; then echo "Package refers to the build tree" >&2; exit 1; fi
if find "$root" -name config.toml -print -quit | grep -q .; then exit 1; fi
echo "Arch package contents and private library resolution passed."
