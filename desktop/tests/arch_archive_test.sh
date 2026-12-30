#!/usr/bin/env bash
set -euo pipefail
out=${1:?Pass the package output directory}
version=${2:?Pass the package version}
pkg="$out/sheprdr-$version-1-x86_64.pkg.tar.zst"
sources="$out/sheprdr-$version-source.tar.gz"
test -s "$pkg" || { echo "Missing pacman package" >&2; exit 1; }
pacman -Qp "$pkg" | grep -Fx "sheprdr $version-1"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
bsdtar -xf "$pkg" -C "$work"
for name in python ffmpeg v4l-utils xrdp v4l2loopback-dkms; do
    if ! grep -Eq "^optdepend = $name: .+" "$work/.PKGINFO" || grep -Eq "^depend = $name([<>=]|$)" "$work/.PKGINFO"; then
        echo "Expected optional camera dependency for $name" >&2
        exit 1
    fi
done
qt_version=$(pkg-config --modversion Qt6Core)
if ! grep -Fxq "depend = qt6-base>=${qt_version%.*}" "$work/.PKGINFO"; then
    echo "Missing Qt runtime version in package metadata" >&2
    exit 1
fi
if grep -Eq '^depend = (lib)?sndio([.=]|$)' "$work/.PKGINFO"; then
    echo "Unexpected sndio dependency in package metadata" >&2
    exit 1
fi
for lib in libavcodec libavutil libavdevice libavfilter libavformat libswresample libswscale \
           libicuuc libicui18n libicuio libicudata; do
    if ! grep -Eq "^depend = $lib[.]so=[0-9]+-64$" "$work/.PKGINFO"; then
        echo "Missing versioned dependency for $lib" >&2
        exit 1
    fi
done
"$(dirname "$0")/arch_test.sh" "$work"
test -s "$sources" || { echo "Missing source archive" >&2; exit 1; }
bsdtar -tf "$sources" >"$work/sources"
for source in desktop/src/main.cpp desktop/arch/PKGBUILD desktop/arch/build.sh scripts/build-deps.sh \
              scripts/xrdp_camera.py scripts/sheprdr-camera.service \
              vendor/src/freerdp/LICENSE vendor/src/moonlight-common-c/{LICENSE.txt,enet/LICENSE,nanors/LICENSE} \
              desktop/build/deps/toml.hpp desktop/protocols/hyprland-lock-notify-v1.xml; do
    grep -Fxq "sheprdr-$version/$source" "$work/sources" || { echo "Missing $source" >&2; exit 1; }
done
if grep -Eq '/(config\.toml|\.git/|[^/]*\.local\.toml)$' "$work/sources"; then exit 1; fi
echo "Arch package metadata and source archive passed."
