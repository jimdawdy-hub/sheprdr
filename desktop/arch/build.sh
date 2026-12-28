#!/usr/bin/env bash
# Package this checkout without installing anything on the build host.
set -euo pipefail
cd "$(dirname "$0")/../.."
export SHEPRDR_ROOT=$PWD
out=$PWD/desktop/build
mkdir -p "$out"
export SHEPRDR_BUILD=${SHEPRDR_BUILD:-$out/arch}
work=$(mktemp -d "${TMPDIR:-$out}/sheprdr-arch.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
export TMPDIR=$work TMP=$work TEMP=$work GOTMPDIR=$work
export GOFLAGS=-trimpath
# On recent Arch systems openssl provides version 4. Both bridges use
# version 3, installed in a version-specific include and link directory.
if [[ -f /usr/include/openssl-3/openssl/opensslv.h ]]; then
    # FreeRDP records compiler flags in its libraries. Use system paths
    # directly so an include directory never identifies the build tree.
    export CMAKE_INCLUDE_PATH="/usr/include/openssl-3${CMAKE_INCLUDE_PATH:+:$CMAKE_INCLUDE_PATH}"
    export CMAKE_LIBRARY_PATH="/usr/lib/openssl-3${CMAKE_LIBRARY_PATH:+:$CMAKE_LIBRARY_PATH}"
    export PKG_CONFIG_PATH="/usr/lib/openssl-3/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
    export CFLAGS="${CFLAGS:-} -I/usr/include/openssl-3"
    export CXXFLAGS="${CXXFLAGS:-} -I/usr/include/openssl-3"
fi
SHEPRDR_ARCH_PACKAGE=1 make native-deps
export CFLAGS="${CFLAGS:-} -ffile-prefix-map=$PWD=."
export CXXFLAGS="${CXXFLAGS:-} -ffile-prefix-map=$PWD=."
mkdir -p "$work/home"
cmake -S desktop -B "$SHEPRDR_BUILD" -G Ninja -DSHEPRDR_ARCH=ON -DCMAKE_BUILD_TYPE=Release
cmake --build "$SHEPRDR_BUILD" --parallel "${SHEPRDR_BUILD_JOBS:-4}"
HOME="$work/home" ctest --test-dir "$SHEPRDR_BUILD" --output-on-failure

mkdir -p "$work/output"
cp desktop/arch/PKGBUILD "$work/"
(
    cd "$work"
    export BUILDDIR=$work PKGDEST=$work/output PKGEXT=.pkg.tar.zst
    export PACKAGER='Sheprdr Contributor <contributor@example.org>'
    makepkg --clean --nosign --noconfirm
)

# Include the actual pinned sources and configuration used for this binary.
version=$(sed -n 's/^pkgver=//p' desktop/arch/PKGBUILD)
tree="$work/sheprdr-$version"
mkdir -p "$tree/desktop/build/deps"
git ls-files -z | bsdtar -cf - --null -T - | bsdtar -xf - -C "$tree"
for project in freerdp moonlight-common-c moonlight-common-c/enet moonlight-common-c/nanors; do
    source="vendor/src/$project"
    mkdir -p "$tree/$source"
    git -C "$source" archive HEAD | bsdtar -xf - -C "$tree/$source"
done
cp "$SHEPRDR_BUILD/deps/toml.hpp" "$tree/desktop/build/deps/"
bsdtar -czf "$work/output/sheprdr-$version-source.tar.gz" -C "$work" "sheprdr-$version"
desktop/tests/arch_archive_test.sh "$work/output" "$version"
mv "$work/output/"* "$out/"
